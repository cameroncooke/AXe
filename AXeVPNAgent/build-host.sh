#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
command -v go >/dev/null
xcodegen generate
xcodebuild -project AXeVPNAgent.xcodeproj -scheme AXeVPNHost -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$PWD/.build" \
    CODE_SIGN_IDENTITY=- -quiet build
bin="$PWD/.build/Build/Products/Release"
(cd Host/Stack && go build -mod=readonly -trimpath -o "$bin/axe-vpn-stack" .)
"$bin/axe-vpn-host" id
