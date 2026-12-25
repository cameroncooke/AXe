#!/bin/bash
# Builds the Wireless Bridge's runtime, axe-vpn-host, axe-vpn-stack and axe-pair-listen, into
# .build/Build/Products/Release. AXeRemote/build-app.sh runs this for every build of AXe for Mac.
set -euo pipefail
cd "$(dirname "$0")"
# Go comes from mise, at the version the repository's mise.toml names, and mise fetches it if it
# is not there yet. Without mise, a Go already on the PATH is used.
if command -v mise >/dev/null; then
    go=(mise exec -- go)
elif command -v go >/dev/null; then
    go=(go)
else
    echo "build-host.sh: Go is needed to build the Wireless Bridge. Install mise (https://mise.jdx.dev), then run: mise install" >&2
    exit 1
fi
xcodegen generate --quiet
xcodebuild -project AXeVPNAgent.xcodeproj -scheme AXeVPNHost -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$PWD/.build" \
    CODE_SIGN_IDENTITY=- -quiet build
bin="$PWD/.build/Build/Products/Release"
(cd Host/Stack && "${go[@]}" build -mod=readonly -trimpath -o "$bin/axe-vpn-stack" .)
# axe-pair-listen asks Apple's pairing service, which comes with Xcode, to accept a first-time
# pairing from a device. The service has no public interface: stub/ declares the part used, and
# the tool finds the real thing on the Mac it runs on, or says it cannot.
private=/Library/Apple/System/Library/PrivateFrameworks
[[ -d "$private/RemotePairing.framework" ]] || {
    echo "build-host.sh: $private/RemotePairing.framework is missing. It comes with Xcode: open Xcode once, or run xcodebuild -runFirstLaunch." >&2
    exit 1
}
xcrun swiftc -O -target arm64-apple-macos14.5 -I Host/PairListen/stub -F "$private" -framework RemotePairing \
    -Xlinker -rpath -Xlinker "$private" Host/PairListen/main.swift -o "$bin/axe-pair-listen"
codesign --force --sign - "$bin/axe-pair-listen"
# The host must run where it was built. It makes a key the first time it runs, so it is given a
# folder of its own for this: a build leaves this Mac's own key, or the lack of one, as it was.
scratch=$(mktemp -d "${TMPDIR:-/tmp}/axe-vpn-host-check.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
AXE_REMOTE_HOME="$scratch" "$bin/axe-vpn-host" id >/dev/null
