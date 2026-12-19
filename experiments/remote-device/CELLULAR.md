# Starting an Xcode session over mobile data

12 December 2026, iPhone Duo, iOS 27.3 (24C65), Xcode 27.3 beta, devicectl 699.2. Local changes on `c26cb4a2a`. The Mac and the Duo already trusted each other in Xcode. The Duo had Developer Mode on. AXe Mirror Dev 1.2 (43) had a separate VPN identity from its Mirror identity. The iPad was outside this investigation.

## Decision

The [follow-up investigation](STARTUP-OPTIONS.md) added a shared IPv4 subnet, IPv6 and a one-packet queue. The Mac reported three TCP opens with Wi-Fi off during brief mobile data interruptions. The direct Apple protocol handshake timed out. Fresh Xcode startup remains unverified.

Keep the Xcode tunnel open when leaving Wi-Fi. For a fresh start away from the Mac, first try a trusted Wi-Fi network with internet access or a second phone's hotspot. A new session with just the Duo on mobile data remains unsolved. The strongest result is the controlled comparison below. It locates the failing connection without assuming an undocumented iOS rule.

```text
Mac                                                 Duo
Xcode → Apple control connection → AXe bridge ─┐
                                              ├─ AXe VPN → Apple pairing service
Xcode → established development tunnel ────────┘           or open development stream

On mobile data with an existing tunnel      Live reads succeeded
On mobile data after starting a new VPN     VPN connected, fresh pairing TCP refused
After rejoining Wi-Fi on that same VPN      Pairing answered, Xcode connected
After returning to mobile data              Live reads succeeded, fresh TCP refused
```

The Mac runs a userspace IP stack. Mirror Dev runs an iOS packet tunnel. The VPN can carry either connection. The initial Apple connection negotiates a separate data connection. The latter can survive the initial connection closing. The AXe app's VPN indicator describes the VPN only. The Mac verifies the development tunnel with a live read and traffic on the expected data socket.

## Controlled comparison

Times are GMT. These checks used the single saved Bonjour service for this paired Duo. No other device or port range was tested. The probe negotiated only the initial Apple handshake. It did not sign in, change trust or start another developer session.

| Time | Condition | Result |
| --- | --- | --- |
| 20:59:52 | Previously established tunnel on mobile data | Xcode still worked. A new connection to the saved service failed in 0.13 s. The old stack reported only a generic failure. |
| 21:01:07–10 | Duo's Personal Hotspot enabled, no client joined | Two fresh connections failed. Between them the Mac read the live lock state through the existing tunnel. |
| 21:01:55–21:02:35 | Home Wi-Fi restored, existing tunnel active | The same advertised port answered directly on Wi-Fi. New attempts through this VPN session still failed. Wi-Fi alone did not guarantee success. The public Bonjour identity had rotated. |
| 21:03–21:04 | Stopped the old managed session, updated the app on Wi-Fi, recaptured the Duo record | Same port, 49152. Verified Mirror opened the Mac's simulator and app lists with VPN off. Enabled Developer VPN independently. Two VPN probes returned protocol 26 and allowed incoming tunnels. |
| 21:05:13–37 | Network change in progress | Both refusals and one successful handshake occurred. The exact switch time is unknown. These samples do not establish a fresh cellular session. |
| 21:05:50–21:06:21 | Owner confirmed mobile data after disconnecting Wi-Fi in Control Centre | Repeated TCP refusals. CoreDevice still listed a connection briefly. A lock-state read timed out. The inventory then changed to unavailable. |
| 21:06–21:07 | Mac bridge on Ethernet, Apple using Mac Wi-Fi | The connection from en0 to en10 stayed at SYN sent. This was a separate Mac routing problem. |
| 21:08:52–56 | Started the managed host on en0. Fresh VPN on mobile data. No Xcode tunnel. | Apple connected to the Mac bridge. The Duo's endpoint refused TCP twice. CoreDevice returned 1011, device unreachable. |
| 21:09:14–19 | Owner rejoined home Wi-Fi. No service restart or re-pairing. | The same Mac control socket stayed connected. Apple handshake at 21:09:14. Verified Xcode tunnel at 21:09:19. A fresh lock-state read increased traffic on the new data socket in both directions. |
| 21:09:49–58 | Back on mobile data with Mirror Dev in the background | Live lock-state read succeeded. Data socket received bytes rose from 66,742 to 75,734. All seven AXe doctor checks passed. A fresh pairing connection still returned TCP refusal. |

A TCP refusal means the connection failed before the Apple handshake. It cannot identify which component rejected it. Possible causes include listener lifetime, address or interface scope, a rotating advertisement, or device policy. The successful Wi-Fi transition on the same VPN, port and Mac control connection makes a general failure of the internet route unlikely. One device and OS build cannot establish a rule for other versions.

## Reproduce with the owner's consent

Use the [development build and setup](../../AXeMirror/DEVELOPER-VPN.md). Use only an existing Xcode pairing and the device's verified service record. Capture with the Mac's previous advertisement stopped. Do not stop a working remote session unless local recovery is available.

```sh
.build/debug/axe remote capture --udid "$UDID"
.build/debug/axe remote service start vpn --viewer "$VIEWER" --udid "$UDID" --lan en0
.build/debug/axe remote status --json
```

Use the interface that Apple uses on this Mac. In this run en0 worked. In earlier runs en10 worked. For the one-network handoff, wait for **Apple control connected** before rejoining the Mac's Wi-Fi. Confirm that the Mac's accepted control connection persists. Wait for **ready** before leaving Wi-Fi again.

```sh
xcrun devicectl device info lockState --device "$UDID" -t 18
.build/debug/axe doctor --udid "$UDID"
nettop -L 1 -m tcp -n -x -p "$BRIDGE_PID" -J state,bytes_in,bytes_out
```

The optional diagnostic below uses the private Unix socket of this AXe session and only the port from the Duo's current, verified record. Run from the checkout root. Keep the socket private. The updated stack distinguishes a timeout, a refusal and an unknown connection failure. Older stacks report only the last result.

```sh
/usr/bin/python3 -B experiments/remote-device/bridge.py probe 10.78.69.2 \
  --agent-socket "$AGENT_SOCKET" --port "$SAVED_PORT"
```

A new cellular session counts as successful only if the previous development connection has ended, the device is off Wi-Fi and USB throughout startup, and Xcode establishes a new tunnel that carries a live read for the right device. A new AXe VPN, cached device inventory or a pairing handshake alone cannot establish that result.

## Which changes could help?

Apple describes [Device Hub discovery and wireless development](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub) on a shared Wi-Fi network with IPv6. Its [Xcode networking note](https://developer.apple.com/documentation/technotes/tn3158-resolving-xcode-15-device-connection-issues) explains why VPN routing can affect developer traffic even with a cable. Neither document specifies when the phone accepts a new RemotePairing connection.

| Candidate | Assessment and next discriminating check |
| --- | --- |
| Mac virtual Ethernet or a different Bonjour publisher | Could help local discovery and remove the choice between en0 and en10. We already established Apple's side of the connection on en0 with the phone away. An adapter on the Mac alone has no demonstrated effect on the phone's TCP refusal. [TN3134](https://developer.apple.com/documentation/technotes/tn3134-network-extension-provider-deployment) lists Ethernet tunnels only on macOS. |
| iOS IP tunnel and IPv6 | The [dual-stack AXe run](STARTUP-OPTIONS.md#fresh-start-on-mobile-data) and [earlier Tailscale comparison](README.md#verification-handoff) both returned refusals on IPv4 and IPv6 during normal mobile data use. |
| A local proxy inside Mirror | Apple's [TN3120](https://developer.apple.com/documentation/technotes/tn3120-expected-use-cases-for-network-extension-packet-tunnel-providers) excludes hosting a listener or proxy in a packet tunnel provider. An ordinary app also lacks a persistent foreground-independent developer service. Keep the TCP bridge on the Mac. |
| Duo's own hotspot or Wi-Fi radio only | [Personal Hotspot](https://support.apple.com/en-gb/111785) serves other devices. [Control Centre](https://support.apple.com/en-gb/102412) can leave the radio available while disconnecting. Neither tested state established a new session. A hotspot with another connected client is a different, untested case. |
| Nearby peer or external adapter | [Wi-Fi Aware and peer-to-peer Wi-Fi](https://developer.apple.com/documentation/technotes/tn3111-ios-wifi-api-overview) need another nearby peer. A [USB-C Ethernet adapter](https://support.apple.com/en-gb/105099) could test whether a real Ethernet interface with an internet route also enables the service. These options require hardware. No evidence yet that either enables RemotePairing. |
| Second phone or travel router | Supplies a genuine Wi-Fi association with a mobile uplink. [RoamRun](https://github.com/mh-mobile/RoamRun/blob/main/docs/away.md) reports this works and that an offline access point failed. [RemotePair](https://entner.org/en/apps/remotepair/) and [iOS OTA](https://github.com/lyo-zjz/iOS-OTA) also report a Wi-Fi dependency. This is the most promising field check for AXe. It requires a second device and was unavailable here. |
| Separate deployment and management | [Managed app installation](https://developer.apple.com/documentation/devicemanagement/installing-managing-updating-and-removing-apps) and [device queries](https://developer.apple.com/documentation/devicemanagement/commands-and-queries) can cover some needs on enrolled devices. They do not supply an Xcode debugger. A [paired Mac at the device](README.md#station-over-ssh) can run Xcode over USB and accept remote jobs, at the cost of an additional Mac. |

## Next engineering work

1. Keep the authenticated development stream intact through short network interruptions. Measure recovery with the same TCP stream and with a new one separately. Any reconnection must retain the peer identity, respect revocation immediately and expire after a bounded grace period. This can improve continuity but cannot start a session after the phone restarts.
2. Test startup on another internet-connected Wi-Fi network with no route to the Mac's LAN. Then test real Ethernet with Wi-Fi disabled. Use the same saved service, confirm the record independently after a failed run and compare the result on the same OS. Neither test alone proves pure cellular startup.
3. Send Apple a minimal reproduction with system versions, timestamps and the two interface conditions. Ask whether there is a supported opt-in for an already trusted developer Mac over a private IP tunnel. Do not include pairing keys, packet contents or identifying details in a public report.
