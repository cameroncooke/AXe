#!/bin/bash
# Checks first-time Xcode pairing over the Developer VPN from end to end, with no device.
#
# The Mac's side runs on another Mac over ssh, as it does on a cloud Mac with nobody at its
# screen, and this Mac plays the device with the code the device runs. Everything is checked
# but Apple's own pairing, which takes a real device and a person to type the code: the Mac
# offers itself only to a device it does not know, the device lists it, a tap reaches the far
# Mac's pairing service, a try that ends is followed by another, a pairing helper that dies is
# replaced, the Mac stops being pairable when the device goes, a device Xcode trusts is
# offered nothing, and one whose pairing was removed while it was away is offered the Mac again.
#
# Usage: check-pairing.sh SSH_HOST     after build-host.sh. SSH_HOST needs Xcode 27 or later.
# It makes a folder under /tmp on both Macs and removes it, and for about two minutes the far
# Mac can be paired with from a device on its own network, as with Xcode's Pair Nearby Device.
set -euo pipefail
cd "$(dirname "$0")"
remote=${1:?Usage: check-pairing.sh SSH_HOST}
# This Mac plays the device, and the stand-in taps the first pairable Mac it finds listed here.
# While this Mac's own bridge is offering a pairing, that is this Mac, and the tap never
# reaches the far one.
if pgrep -x axe-pair-listen >/dev/null; then
    echo "check-pairing.sh: this Mac's own Wireless Bridge is offering a pairing now. Stop it first (axe remote service stop bridge), or finish that pairing." >&2
    exit 1
fi
bin="$PWD/.build/Build/Products/Release"
xcodegen generate --quiet
xcodebuild -project AXeVPNAgent.xcodeproj -scheme AXeVPNDeviceStandIn -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$PWD/.build" CODE_SIGN_IDENTITY=- -quiet build
for tool in axe-vpn-host axe-vpn-stack axe-pair-listen axe-vpn-device-standin; do
    [[ -x "$bin/$tool" ]] || { echo "check-pairing.sh: $tool is not built. Run build-host.sh first." >&2; exit 1; }
done

work=$(mktemp -d "${TMPDIR:-/tmp}/axe-pairing-check.XXXXXX")
far=$(ssh "$remote" 'mktemp -d /tmp/axe-pairing-check.XXXXXX')
standin=
stop_device() {
    [[ -n "$standin" ]] || return 0
    kill "$standin" 2>/dev/null || true
    wait "$standin" 2>/dev/null || true
    standin=
}
cleanup() {
    stop_device
    # Only what this made: the host it started, by its process ID, and its own folder.
    ssh "$remote" "[ -f '$far/host.pid' ] && kill \$(cat '$far/host.pid') 2>/dev/null; rm -rf '$far'" || true
    rm -rf "$work"
}
trap cleanup EXIT

failed() {
    echo "FAILED: $1" >&2
    echo "--- device" >&2; cat "$work"/device-*.log >&2 2>/dev/null || true
    echo "--- far Mac" >&2; ssh "$remote" "cat '$far/host.log'" 2>/dev/null | sed -E 's/[a-f0-9]{64}/<id>/g; s/device-record .*/device-record <record>/' >&2 || true
    exit 1
}
# near FILE PATTERN SECONDS [COUNT]: the device's log has the line, COUNT times.
near() {
    for ((i = 0; i < $3 * 2; i++)); do
        [[ $(grep -c -- "$2" "$1" 2>/dev/null || true) -ge ${4:-1} ]] && return 0
        sleep 0.5
    done
    failed "the device never said \"$2\" (${4:-1} times) within $3 s"
}
# farther PATTERN SECONDS [COUNT]: the far Mac's host has printed the line, COUNT times.
farther() {
    for ((i = 0; i < $2; i++)); do
        [[ $(ssh "$remote" "grep -c -- '$1' '$far/host.log'" 2>/dev/null || true) -ge ${3:-1} ]] && return 0
        sleep 1
    done
    failed "the far Mac never said \"$1\" (${3:-1} times) within $2 s"
}
helpers() { ssh "$remote" "pgrep -P \$(cat '$far/host.pid') -x axe-pair-listen | wc -l" | tr -d ' '; }
step() { echo "ok  $1"; }

device=$("$bin/axe-vpn-device-standin" id "$work/device.key")
ssh "$remote" "mkdir -p '$far/AXeVPN' '$far/home'"
scp -q "$bin/axe-vpn-host" "$bin/axe-vpn-stack" "$bin/axe-pair-listen" "$remote:$far/AXeVPN/"
host=$(ssh "$remote" "AXE_REMOTE_HOME='$far/home' '$far/AXeVPN/axe-vpn-host' id")
# The host's input is a pipe held open, as the bridge holds it: what the bridge would tell it
# is written there, and it ends when the pipe does.
ssh "$remote" "cd '$far' && mkfifo control && (nohup sh -c 'exec 3<>control; AXE_REMOTE_HOME=$far/home exec ./AXeVPN/axe-vpn-host serve $device --control <&3' > host.log 2>&1 & echo \$! > host.pid)"
farther '^online ' 30
step "The far Mac's VPN host is up with nobody at its screen"

run=0
start_device() {
    run=$((run + 1))
    log="$work/device-$run.log"
    "$bin/axe-vpn-device-standin" run "$work/device.key" "$host" "$@" > "$log" 2>&1 &
    standin=$!
    near "$log" '^vpn connected' 30
}

start_device --tap --record
[[ $(helpers) == 0 ]] || failed "the far Mac was pairable before it had waited to see whether Xcode knows the device"
farther '^pair-offer listening' 20
near "$log" '^pair-relay listed' 20
step "A device Xcode does not know is offered the Mac, and lists it"
near "$log" '^pair-relay connected' 20
farther '^pair-relay connected' 10
step "A tap on the listing reaches the far Mac's own pairing service"
near "$log" '^pair-relay listed' 30 2
step "A try that ends without pairing is followed by another"

ssh "$remote" "kill \$(pgrep -P \$(cat '$far/host.pid') -x axe-pair-listen)"
farther '^pair-offer listening' 30 2
near "$log" '^pair-relay listed' 30 3
step "A pairing helper that dies is replaced, and the Mac is listed again"

stop_device
farther '^pair-offer withdrawn' 20
[[ $(helpers) == 0 ]] || failed "the far Mac was still pairable after the device's VPN went off"
step "The Mac stops being pairable when the device's VPN goes off"

start_device
near "$log" '^pair-relay listed' 30
ssh "$remote" "echo settled > '$far/control'"
farther '^pair-settled' 10
near "$log" '^pair-relay paired' 30
[[ $(helpers) == 0 ]] || failed "the far Mac was still pairable after Xcode trusted the device"
step "Once Xcode trusts the device the offer is withdrawn, and the device is told it is paired"

stop_device
farther '^disconnected' 20 2
start_device
ssh "$remote" "echo settled > '$far/control'"
near "$log" '^pair-relay not-needed' 20
[[ $(helpers) == 0 ]] || failed "the far Mac offered itself to a device Xcode trusts"
step "A device Xcode still trusts when its VPN connects again is offered nothing"

# The pairing is removed while the device is away: the bridge has nothing to say this time.
stop_device
farther '^disconnected' 20 3
start_device
near "$log" '^pair-relay listed' 30
[[ $(helpers) == 1 ]] || failed "the far Mac was not pairable for a device whose pairing had been removed"
step "A device whose pairing was removed while its VPN was off is offered the Mac again"

# A bridge started for a device Xcode knew says so once, and stops by itself if that changes.
ssh "$remote" "echo known > '$far/control'"
farther '^pair-settled' 10 3
stop_device
farther '^disconnected' 20 4
start_device
near "$log" '^pair-relay not-needed' 20
[[ $(helpers) == 0 ]] || failed "the far Mac offered itself to a device its bridge was started for"
step "A device the bridge was started for is offered nothing, without being asked about again"
echo "First-time pairing: all checks passed, between this Mac and $remote."
