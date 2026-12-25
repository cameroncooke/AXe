# AXe Mirror developer VPN

AXe Mirror has a packet tunnel for a Mac that already has Xcode trust on this device. It is in the app as it ships, from version 1.3 (`project.yml`), marked beta and off until it is turned on for a Mac. `project-novpn.yml` builds the app without it, for an Apple ID that cannot sign a packet tunnel.

AXe Mirror Dev is the same app under an identifier of its own, so that a development copy can sit beside the one from the App Store. The verification below was done with it, when it was the only build with the VPN (then `project-vpn.yml`, `AXeMirrorVPN.xcodeproj`).

## Build

From the repository root, run:

```sh
xcodegen generate --spec AXeMirror/project-dev.yml
open AXeMirror/AXeMirrorDev.xcodeproj
```

Build the AXeMirror scheme. AXe Mirror Dev uses `com.cameroncooke.axemirror.dev` so the two apps can coexist; the app itself is `com.cameroncooke.axemirror`. The extension's identifier is the app's with `.tunnel` after it. Both targets require the Packet Tunnel capability and access to the shared Keychain group, the app's identifier with `.vpn.shared` after it (all three follow `AXE_APP_ID`). The app retains its private Keychain group for the viewer identity, so the Macs paired with an earlier version stay paired. The standalone VPN Agent uses a different group.

For a signed build, confirm the team, identifiers and provisioning profiles for both targets. The app and the extension take their version and build number from `version.yml`.

## Connect

1. Run `axe remote pair` on the Mac. In Mirror, scan the code or enter it manually. The app and Mac exchange separate public VPN IDs during pairing, and again each time the app connects, so a Mac paired before the app had the VPN needs no pairing again. The VPN stays off.
2. Complete the Mac's device setup and start its VPN service. Use `axe remote service --help` for the command options.
3. Each paired Mac is one card. **Connect** opens the Mac's screen, which has three sections: **Simulators**, **Apps** and **Developer VPN**. Developer VPN shows this Mac’s VPN status and its controls. If the Mac cannot be reached, the screen that says so has a **Developer VPN** button too, since the VPN does not need AXe Server. **Pair** pairs another Mac. If Developer VPN says the Mac runs an older AXe, update AXe on the Mac.
4. Check the Mac name. Select **Connect VPN** and approve the iOS configuration. This can disconnect another VPN and use mobile data. Only connect to a Mac you trust for development.
5. The screen then lists what is left: **VPN connected**, **Xcode connects**, **Go anywhere**. On any Wi-Fi network, a hotspot included, Xcode connects by itself and there is nothing to do. A step for you is added to the list only when the Mac knows it is needed:
   - **Join a Wi-Fi network** on mobile data alone, where the device refuses a new connection from Xcode. Any network will do, not only the Mac's.
   - **Turn Wi-Fi off** or **Unplug this device** when Xcode still reaches the device on the Mac's own network or by cable, and has to let go of that first.

   **Xcode connected** is said after a live read of the device through the VPN, not when the VPN connects. The packet tunnel runs independently of the Mirror screen.
6. Use **Disconnect VPN** to stop. **Forget This Mac** also removes its matching VPN profile. To revoke the pairing on the Mac, use `axe remote unpair`.

## What needs the Mac's network, and what does not

Nothing, with AXe Mirror 1.3 and AXe 2.4. The two things that used to be done once on the Mac's network or by cable are now done over the VPN: the device sends the Mac its own discovery record, so there is nothing to capture, and a device Xcode has not met is paired from its own Settings (the app's step list says **Pair this device with Xcode** and shows the code to type; see [First-time pairing with Xcode](../AXeVPNAgent/README.md#first-time-pairing-with-xcode)). On 22 December 2026 an iPad joined to a phone's hotspot was paired with AXe Mirror by code and connected to Xcode from nothing in 27 seconds, and on 23 December an iPad on a hotspot was paired with Xcode on a Mac that had never met it.

A Mac that runs an AXe from before 2.4 still needs both done on its network first, and the app asks for them as before.

What a device still will not do is start a new connection with Xcode on mobile data alone: 12 of 12 were refused on the Duo. A connection that is already open carries on there.

The Wireless Bridge serves one device at a time. A second device's Developer VPN screen says which device the Mac's bridge is set up for, in place of connecting and waiting.

## If the link fails

From build 78, an active Mirror packet tunnel tries to reconnect to the same Mac for up to 90 seconds after a transport error. It leaves the private IP addresses and routes in place. The updated Mac bridge keeps the TCP connections for 30 seconds after it detects the loss. The running extension must authenticate as the same device and present the same temporary session ID. A fresh VPN start cannot use the old connections.

The extension sends its session ID over the authenticated link. If registration did not arrive, the Mac is older or the saved session expired, the extension can open a fresh VPN. Xcode may then need Wi-Fi again. Wait for a live Xcode read before relying on the connection. Turning off the VPN, stopping the extension or restarting the device ends automatic recovery. VPN On Demand stays off.

On 22 December 2026 the Duo resumed after a forced transport close on home Wi-Fi. The same data socket carried another verified lock read five seconds later. Apple also had a direct path. This check does not establish recovery after an overnight idle period or loss of the Apple tunnel on mobile data.

## Verification on 12 December 2026

### Signed development build

Registered separate development IDs for the app and extension. Enabled Network Extensions on both. Each development profile included only the iPhone Duo. The following command builds the variant with those local profiles.

```sh
DERIVED="$(mktemp -d)"
xcodegen generate --spec AXeMirror/project-vpn.yml
xcodebuild -project AXeMirror/AXeMirrorVPN.xcodeproj -scheme AXeMirror \
  -configuration Release -destination 'generic/platform=iOS' -derivedDataPath "$DERIVED" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY='Apple Development' \
  'AXE_PROFILE_AXeMirror=AXe Mirror Duo Development' \
  'AXE_PROFILE_AXeMirrorTunnel=AXe Mirror Tunnel Duo Development' \
  'PROVISIONING_PROFILE_SPECIFIER=$(AXE_PROFILE_$(TARGET_NAME))' build
APP="$DERIVED/Build/Products/Release-iphoneos/AXe Mirror.app"
codesign --verify --deep --strict "$APP"
```

The installed copy came from a separate build directory with the same Swift sources, development IDs, display names and Keychain group. The project above then built and passed the signature check in the checkout.

1. Ran `xcrun devicectl device install app --device "$UDID" "$APP"`. Read back AXe Mirror Dev 1.2 (43) with `xcrun devicectl device info apps --device "$UDID" --bundle-id com.cameroncooke.axemirror.dev`.
2. Launched the app with `xcrun devicectl device process launch --device "$UDID" com.cameroncooke.axemirror.dev`. Selected **Pair with your Mac** and **Type the code**. Ran `.build/debug/axe remote pair --json`. Entered the one-time code with AXe and tapped **Pair**.
3. The app confirmed the Mac. The CLI emitted `paired`. Verified distinct 64-character `id` and `vpnDeviceID` values in `.build/debug/axe remote devices --json`. The previous viewer remained paired.

### Changeover to AXe Mirror Dev

On 12 December 2026 I stopped the standalone Mac VPN server after pairing. The existing Mirror server continued to run. I selected the Duo's new viewer ID and reused the Bonjour record captured on home Wi-Fi.

```sh
.build/debug/axe remote service start bridge --viewer "$VIEWER" --udid "$UDID" --lan en10
.build/debug/axe remote status --json
```

1. With Wi-Fi off, the Duo connected to the new host from **Developer VPN** in AXe Mirror Dev. The CLI reported that it was waiting for Wi-Fi. On the Mac, `lsof -nP -a -p "$BRIDGE_PID" -iTCP` showed an established Apple control connection on the bridge listener.
2. The Duo rejoined home Wi-Fi. The CLI reported `ready`. The bridge had two established connections. During a fresh lock-state read, the byte counts on the second connection increased in both directions.
3. The user put Mirror Dev in the background and switched back to mobile data. I ran the following commands on the Mac.

```sh
xcrun devicectl device info lockState --device "$UDID" -t 18
xcrun devicectl device info processes --device "$UDID" -t 35 -q -j -
.build/debug/axe doctor --udid "$UDID"
nettop -L 1 -m tcp -n -x -p "$BRIDGE_PID" -J state,bytes_in,bytes_out
```

Xcode returned the Duo's live lock state and 435 processes, including `AXeMirrorTunnel`. The previous `AXePacketTunnel` extension was absent. AXe reported all seven device checks ready. A second lock-state read succeeded 20 seconds later. The same bridge connection carried traffic throughout. The host remained running.

This verified an existing Xcode session across a Wi-Fi to mobile handoff. Establishing a fresh Xcode session using only mobile data remains unverified. Installation and LLDB were previously checked with the standalone agent.

### Separate controls and cellular startup

On 12 December 2026 I rebuilt and signed AXe Mirror Dev with the two controls above, then installed it on the Duo using the same commands. The Mac pairing survived the update. With the VPN off, I tapped **Mirror** and confirmed a direct session showing **Simulators** and **Apps**. I closed that session, opened **Developer VPN** and tapped **Connect VPN**. Both the VPN sheet and the paired Mac card showed **Connected**.

`axe remote capture --udid "$UDID"` saved a fresh record on home Wi-Fi while the old bridge was stopped. I verified mobile handoff again with the new build and a fresh Mac VPN host on en0. See [the controlled comparison](../experiments/remote-device/CELLULAR.md). I built the final pairing confirmation text in both variants and verified the development signature. That last text change is pending installation to preserve the active session.

### Original unsigned builds

Using Xcode 27.3 beta, the following unsigned device builds succeeded. The first app contained `PlugIns/AXeMirrorTunnel.appex` with extension point `com.apple.networkextension.packet-tunnel`. The regular Mirror build contained no VPN extension. The app and extension in each VPN build had matching Keychain group settings. The two projects used distinct groups. Signing, profile permission, pairing and traffic on a physical device were outside these build checks.

```sh
xcodegen generate --spec AXeMirror/project-vpn.yml
xcodegen generate --spec AXeMirror/project.yml
xcodebuild -project AXeMirror/AXeMirrorVPN.xcodeproj -scheme AXeMirror -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath /tmp/AXeMirror-VPN.fjiXmp/vpn CODE_SIGNING_ALLOWED=NO build
xcodebuild -project AXeMirror/AXeMirror.xcodeproj -scheme AXeMirror -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath /tmp/AXeMirror-VPN.fjiXmp/mirror CODE_SIGNING_ALLOWED=NO build
xcodebuild -project AXeVPNAgent/AXeVPNAgent.xcodeproj -scheme AXeVPNAgent -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath /tmp/AXeMirror-VPN.fjiXmp/agent CODE_SIGNING_ALLOWED=NO build
plutil -lint AXeMirror/Mirror*.entitlements AXeMirror/Mirror*-Info.plist
```
