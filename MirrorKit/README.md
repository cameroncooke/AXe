# MirrorKit

Everything the AXe viewer does, in modules that build for iOS and macOS alike. AXe Mirror for iPhone and iPad and AXe for Mac are thin layers over it: each supplies the few things only its platform has, and nothing else. A bug is fixed once and a feature is written once.

## The modules

Each module may use the ones above it, never one below.

| Module | Contents |
|---|---|
| `MirrorProtocol` | The files shared with the `axe` command: pairing, relays, settings, the wire format, the simulator list, builds, layout rules. A link to `Sources/AXe/Mirror/Shared`, so the app and the command cannot disagree |
| `MirrorCore` | This device's identity and paired Macs (`MirrorModel`), the connection and video decoder (`MirrorClient`), and the seam a platform fills in (`MirrorPlatform`) |
| `MirrorSession` | One connection to a Mac from start to finish (`StreamSession`), the pointer a trackpad moves, and the server iOS installs a build from |
| `MirrorUI` | Drawn scenes, layout helpers, the folding iPhone Duo (`DuoFoldModel`: its layers, its hinge and what a drag, a pinch or a tap does to it; each app puts it in a view and passes it its own gestures), the views a platform supplies (`MirrorPlatformViews`) and the modifiers the two platforms spell differently |
| `PairingFeature` | Pairing with a code, typed or scanned, and the Macs on this network that can be asked to show one (`NearbyMacs`) |
| `SimulatorsFeature` | The Mac's simulators: the list, a new one, the Info sheet |
| `BuildsFeature` | The Mac's builds and installing one |
| `HubFeature` | The menu a Mac opens on |
| `SigningFeature` | The signing key this device keeps for its Macs: the screen for all of them, a Mac's own section, and the sheet that signs in to Apple to make or revoke a key (`AppleKeySheet`, over `AppleKeys` in `MirrorCore`), which AXe for Mac shows too |
| `StreamFeature` | The simulator on screen with its controls |

## The rule

No module imports UIKit or AppKit, and none has an `#if os(...)` of its own. What differs between the platforms goes through one of two seams, both set once when the app starts:

- `MirrorPlatform.current` (in `MirrorCore`): what the system does for the app. The device's name, the pasteboard, opening a URL, keeping the screen awake, background time, the surface a picture is drawn on, the Developer VPN, and the few facts the screens ask of it: whether there is a camera, whether builds can be installed, whether the picture's room follows the picture as a Mac window does.
- `MirrorPlatformViews.current` (in `MirrorUI`): the views only a platform can draw. The surface in SwiftUI, the trackpad, the camera scanner, the tutorial video. One a platform leaves out is simply not offered.

SwiftUI modifiers that exist on one platform only are wrapped once in `MirrorUI/PlatformViews.swift` (`inlineTitle()`, `groupedList()`, `covers(item:)`, `.barTrailing` and so on). That file is the only place with platform conditions.

If a change needs something new from the platform, add it to a seam and fill it in from each app. Do not copy a screen into an app to change it there.

## Building

```bash
swift build        # macOS
swift test
```

The iOS app builds the package as part of itself: see [AXeMirror/README.md](../AXeMirror/README.md).
