# AXe Mirror developer VPN

The optional project includes a packet tunnel for a Mac that already has Xcode trust on this device. The regular `project.yml` build keeps its existing signing requirements and has no VPN extension.

## Build

From the repository root, run:

```sh
xcodegen generate --spec AXeMirror/project-vpn.yml
open AXeMirror/AXeMirrorVPN.xcodeproj
```

Build the AXeMirror scheme. AXe Mirror Dev uses `com.cameroncooke.axemirror.dev` so the two apps can coexist. The extension uses `com.cameroncooke.axemirror.dev.tunnel`. Both targets require the Packet Tunnel capability and access to the shared Keychain group `$(AppIdentifierPrefix)com.cameroncooke.axemirror.dev.vpn.shared`. The app retains its private Keychain group for the viewer identity. The standalone VPN Agent uses a different group.

For a signed build, confirm the team, identifiers and provisioning profiles for both targets. Keep the extension version and build number in `project-vpn.yml` aligned with `project.yml`.

## Connect

1. Run `axe remote pair` on the Mac. In Mirror, scan the code or enter it manually. The app and Mac exchange separate public VPN IDs during pairing. The VPN stays off.
2. Complete the Mac's device setup and start its VPN service. Use `axe remote service --help` for the command options.
3. Each paired Mac has two independent controls. **Mirror** opens simulators and builds. **Developer VPN** shows this Mac’s VPN status and opens the VPN controls. **Add Mac** pairs another Mac. If the pairing lacks a VPN key, update AXe and use **Pair Again**.
4. Check the Mac name. Select **Connect VPN** and approve the iOS configuration. This can disconnect another VPN and use mobile data. Only connect to a Mac you trust for development.
5. Check the active Mac in **Developer VPN**. Check the device in Xcode separately. VPN status alone does not prove that a developer session works. The packet tunnel runs independently of the Mirror screen.
6. Use **Disconnect VPN** to stop. **Forget This Mac** also removes its matching VPN profile. To revoke the pairing on the Mac, use `axe remote unpair`.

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
