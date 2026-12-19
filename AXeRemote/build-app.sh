#!/bin/bash
# Builds AXe Remote.app with its own copy of axe inside, signed from the inside out.
#
#   AXeRemote/build-app.sh --payload <folder> --out <folder> [options]
#
#   --payload <folder>     axe as a release ships it: axe, Frameworks and AXe_AXe.bundle side by side
#                          (or as `swift build` leaves it, with the two frameworks beside axe)
#   --out <folder>         where "AXe Remote.app" goes
#   --version <x.y.z>      the app's version; a release gives it the version of the axe inside (default 0.0.0)
#   --build <x.y.z.n>      what an update compares (default: the version and .1); see scripts/remote-app.sh
#   --identity <name>      the signing identity (default "-", ad hoc, which runs on this Mac only)
#   --feed-url <url>       where the app looks for updates; with --update-key, turns updates on
#   --update-key <key>     the public half of the Sparkle signing key
#   --bridge <folder>      the Wireless Bridge runtime to include: axe-vpn-host and axe-vpn-stack,
#                          as AXeVPNAgent/build-host.sh leaves them in .build/Build/Products/Release
#   --configuration <name> Debug or Release (default Release)
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
payload='' out='' version=0.0.0 build='' identity=- feed='' key='' bridge='' configuration=Release

while [[ $# -gt 0 ]]; do
    case "$1" in
        --payload) payload=$2 ;;
        --out) out=$2 ;;
        --version) version=$2 ;;
        --build) build=$2 ;;
        --identity) identity=$2 ;;
        --feed-url) feed=$2 ;;
        --update-key) key=$2 ;;
        --bridge) bridge=$2 ;;
        --configuration) configuration=$2 ;;
        *) echo "Unknown option: $1" >&2; exit 64 ;;
    esac
    shift 2
done

fail() { echo "build-app.sh: $1" >&2; exit 1; }
[[ -n "$payload" && -n "$out" ]] || fail "--payload and --out are required."
[[ -x "$payload/axe" && -d "$payload/AXe_AXe.bundle" ]] || fail "$payload does not hold axe and AXe_AXe.bundle."
frameworks=Frameworks
[[ -d "$payload/Frameworks" ]] || frameworks=.
[[ -d "$payload/$frameworks/FBControlCore.framework" && -d "$payload/$frameworks/FBSimulatorControl.framework" ]] \
    || fail "$payload does not hold axe's two frameworks."
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "--version must be three numbers, such as 2.4.0."
build=${build:-$version.1}
[[ "$build" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "--build must be four numbers, such as 2.4.0.1."
if [[ -n "$feed" && -z "$key" ]] || [[ -z "$feed" && -n "$key" ]]; then fail "--feed-url and --update-key go together."; fi
if [[ -n "$bridge" ]]; then
    [[ -x "$bridge/axe-vpn-host" && -x "$bridge/axe-vpn-stack" ]] || fail "$bridge does not hold axe-vpn-host and axe-vpn-stack."
fi
payload=$(cd "$payload" && pwd)
mkdir -p "$out"
out=$(cd "$out" && pwd)
derived=${AXE_REMOTE_DERIVED_DATA:-"$here/.build/xcode"}

cd "$here"
xcodegen generate --quiet
# The app is for Apple silicon, as is the part of axe it drives.
xcodebuild -project AXeRemote.xcodeproj -scheme AXeRemote -configuration "$configuration" \
    -derivedDataPath "$derived" -destination 'platform=macOS,arch=arm64' -quiet \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGN_IDENTITY=- \
    MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" \
    AXE_REMOTE_FEED_URL="$feed" AXE_REMOTE_UPDATE_KEY="$key" build

app="$out/AXe Remote.app"
rm -rf "$app"
ditto "$derived/Build/Products/$configuration/AXe Remote.app" "$app"

# axe goes in as a release lays it out, so it finds its frameworks and resources beside itself.
tool="$app/Contents/Resources/axe"
mkdir -p "$tool"
ditto "$payload/axe" "$tool/axe"
for framework in FBControlCore FBSimulatorControl; do
    ditto "$payload/$frameworks/$framework.framework" "$tool/$frameworks/$framework.framework"
done
ditto "$payload/AXe_AXe.bundle" "$tool/AXe_AXe.bundle"
if [[ -n "$bridge" ]]; then
    install -d -m 755 "$tool/AXeVPN"
    install -m 755 "$bridge/axe-vpn-host" "$bridge/axe-vpn-stack" "$tool/AXeVPN/"
    install -m 644 "$root"/experiments/remote-device/{server,bridge,discovery}.py "$tool/AXeVPN/"
fi

# Sign the innermost code first: each signature seals what is inside it.
# An ad hoc signature has no team, and the hardened runtime only loads frameworks of the app's own team,
# so the hardened runtime is for real identities.
options=(--force --sign "$identity")
[[ "$identity" == "-" ]] || options+=(--options runtime --timestamp)
sparkle="$app/Contents/Frameworks/Sparkle.framework"
codesign "${options[@]}" "$sparkle/Versions/B/XPCServices/Installer.xpc"
codesign "${options[@]}" --preserve-metadata=entitlements "$sparkle/Versions/B/XPCServices/Downloader.xpc"
codesign "${options[@]}" "$sparkle/Versions/B/Autoupdate"
codesign "${options[@]}" "$sparkle/Versions/B/Updater.app"
codesign "${options[@]}" "$sparkle"
for framework in "$tool/$frameworks"/*.framework; do
    codesign "${options[@]}" "$framework"
done
if [[ -n "$bridge" ]]; then
    codesign "${options[@]}" "$tool/AXeVPN/axe-vpn-host" "$tool/AXeVPN/axe-vpn-stack"
fi
codesign "${options[@]}" --entitlements "$root/entitlements.plist" "$tool/axe"
codesign "${options[@]}" "$app"
codesign --verify --deep --strict "$app"

# The copy inside must run from where it now is, and find its resources there.
"$tool/axe" --version >/dev/null || fail "The axe inside the app does not run."
"$tool/axe" init --print >/dev/null || fail "The axe inside the app cannot find its resources."
echo "$app"
