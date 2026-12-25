#!/bin/bash
set -euo pipefail

if [[ $# != 1 || ! -f "$1" || ! -x "$1" ]]; then
    echo "Usage: $0 /path/to/axe" >&2
    exit 2
fi
cli=$(/usr/bin/python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$1")
destination="$(dirname "$cli")/AXeVPN"
cd "$(dirname "$0")"
bin=.build/Build/Products/Release
if [[ ! -x "$bin/axe-vpn-host" || ! -x "$bin/axe-vpn-stack" || ! -x "$bin/axe-pair-listen" ]]; then
    echo "Run AXeVPNAgent/build-host.sh first." >&2
    exit 1
fi
install -d -m 755 "$destination"
install -m 755 "$bin/axe-vpn-host" "$bin/axe-vpn-stack" "$bin/axe-pair-listen" "$destination/"
install -m 644 ../experiments/remote-device/{server,bridge,discovery}.py "$destination/"
echo "Installed AXe VPN runtime in $destination"
