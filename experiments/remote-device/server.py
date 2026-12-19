#!/usr/bin/env python3
"""AXe server prototype. Run the VPN host and Xcode bridge together."""

import argparse
import asyncio
from contextlib import AsyncExitStack
import json
import os
from pathlib import Path
import re
import signal
import sys

from discovery import child, event, home, output, profile_path

HERE = Path(__file__).resolve().parent
HOST = (HERE / "axe-vpn-host" if HERE.name == "AXeVPN" else
        HERE.parents[1] / "AXeVPNAgent/.build/Build/Products/Release/axe-vpn-host")
PHONE = "10.78.69.2"
VIEWERS = home() / "mirror/viewers.json"


def authorized(args):
    # A managed session must remain bound to the exact two keys from pairing.
    if not args.viewer:
        return True
    try:
        saved = json.loads(VIEWERS.read_bytes())
        return saved["version"] == 1 and any(
            item["id"] == args.viewer and item.get("vpnDeviceID") == args.device_id
            for item in saved["viewers"])
    except (ValueError, KeyError, OSError, TypeError, AttributeError):
        return False


async def monitor(args):
    parent = os.environ.get("AXE_REMOTE_PARENT", "")
    while True:
        if parent.startswith("bridge:") and parent != f"bridge:{os.getppid()}":
            return
        if not authorized(args):
            event("vpn-revoked")
            return
        await asyncio.sleep(1)


async def connection_state(udid):
    # "device info details" tries the old Wi-Fi address during a handoff.
    # Read the local inventory until the device has left that network.
    listing = json.loads(await output("/usr/bin/xcrun", "devicectl", "list", "devices",
                                      "-q", "-t", "8", "-j", "-"))
    for item in listing["result"]["devices"]:
        props = item["properties"]
        hardware = props["hardware"]
        if hardware.get("udid") == udid and hardware.get("reality") == "physical":
            if props["connection"].get("pairingState") == "paired":
                return props["connection"]["state"]
    raise ValueError("Select a paired physical device by hardware UDID.")


async def bridge(args, socket):
    if args.probe:
        command = ["probe", PHONE, "--port", str(args.probe)]
    else:
        waiting = False
        while True:
            try:
                if await connection_state(args.udid) == "unavailable":
                    break
            except (RuntimeError, asyncio.TimeoutError) as error:
                event("inventory-unavailable", reason=str(error) or "timeout")
            if not waiting:
                event("waiting-for-local-disconnect", udid=args.udid)
                waiting = True
            await asyncio.sleep(2)
        command = ["serve", args.udid, PHONE, "--lan", args.lan, "--wait-for-wifi"]
    async with child(sys.executable, "-B", HERE / "bridge.py", *command,
                     "--agent-socket", socket, stdout=None) as proc:
        code = await proc.wait()
        if code:
            if not args.probe:
                event("bridge-stopped", code=code, action="Reconnect the VPN to retry.")
                return
            raise RuntimeError(f"Xcode bridge exited with code {code}.")


async def sessions(host, args):
    line = None
    attached = None
    try:
        while True:
            line = asyncio.create_task(host.stdout.readline())
            done, _ = await asyncio.wait([line, attached] if attached else [line],
                                         return_when=asyncio.FIRST_COMPLETED)
            if attached in done:
                attached.result()
                if args.probe:
                    return
                attached = None
                await line
            raw = line.result()
            if not raw:
                raise RuntimeError(f"VPN host exited with code {await host.wait()}.")
            kind, _, detail = raw.decode().strip().partition(" ")
            if kind == "disconnected" and attached:
                attached.cancel()
                await asyncio.gather(attached, return_exceptions=True)
                attached = None
            event("vpn-" + kind, detail=detail)
            if kind == "connected":
                if attached:
                    raise RuntimeError("Unexpected second VPN connection.")
                attached = asyncio.create_task(bridge(args, detail))
    finally:
        for task in (line, attached):
            if task:
                task.cancel()
                await asyncio.gather(task, return_exceptions=True)


async def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device_id", help="Public ID shown in AXe VPN Agent")
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--udid", help="Paired physical device with a saved Bonjour record")
    action.add_argument("--probe", type=int, help="Check the device's advertised pairing port once")
    parser.add_argument("--lan", help="Trusted LAN interface used by Apple's daemon")
    parser.add_argument("--viewer", help="Require this paired Mirror viewer for the entire session")
    parser.add_argument("--mirror", type=Path, help="Also start this AXe executable with 'remote'")
    args = parser.parse_args()
    if not re.fullmatch("[a-f0-9]{64}", args.device_id):
        parser.error("Copy the full device ID from AXe VPN Agent.")
    if args.viewer is not None and not re.fullmatch("[a-f0-9]{64}", args.viewer):
        parser.error("Use the full paired viewer ID.")
    if args.probe is not None and not 49152 <= args.probe <= 65535:
        parser.error("Use the high TCP port from the pairing record.")
    if args.udid:
        if not re.fullmatch(r"en\d+", args.lan or ""):
            parser.error("Use --lan with the Mac's trusted LAN interface.")
        await connection_state(args.udid)
        if not profile_path(args.udid).is_file():
            parser.error("Run bridge.py capture for this device on local Wi-Fi first.")
    if not HOST.is_file():
        parser.error("Run AXeVPNAgent/build-host.sh first.")
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        loop.add_signal_handler(sig, asyncio.current_task().cancel)
    async with AsyncExitStack() as stack:
        if not authorized(args):
            event("vpn-revoked")
            return
        host = await stack.enter_async_context(child(HOST, "serve", args.device_id))
        tasks = []
        if args.mirror:
            mirror = await stack.enter_async_context(child(args.mirror.resolve(), "remote", stdout=None))
            tasks.append(asyncio.create_task(mirror.wait()))
        tasks.extend([asyncio.create_task(sessions(host, args)), asyncio.create_task(monitor(args))])
        try:
            done, _ = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
            for task in done:
                code = task.result()
                if code is not None:
                    raise RuntimeError(f"AXe Mirror host exited with code {code}.")
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except asyncio.CancelledError:
        event("stopped")
    except (ValueError, OSError, RuntimeError, asyncio.TimeoutError) as error:
        event("error", reason=str(error) or "operation timed out")
        sys.exit(1)
