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
import time

from discovery import NOT_PAIRED, RECORD_STALE, NotPaired, RecordStale, child, connection_state, device_record, event, home, profile_path

HERE = Path(__file__).resolve().parent
HOST = (HERE / "axe-vpn-host" if HERE.name == "AXeVPN" else
        HERE.parents[1] / "AXeVPNAgent/.build/Build/Products/Release/axe-vpn-host")
PHONE = "10.78.69.2"
VIEWERS = home() / "mirror/viewers.json"
# How long, in seconds, a device on Wi-Fi may leave its pairing service unnamed once its VPN is up.
# One that trusts a Mac names it within a second.
UNLISTED_AFTER = 15


def authorized(args, viewers=None):
    """A managed session stays bound to the exact two keys from pairing. One that finds its
    device over the VPN also needs that device's app to have said it sends its record."""
    if not args.viewer:
        return not args.discover
    try:
        saved = json.loads((viewers or VIEWERS).read_bytes())
        return saved["version"] == 1 and any(
            item["id"] == args.viewer and item.get("vpnDeviceID") == args.device_id
            and (not args.discover or "deviceDiscovery" in item.get("hello", {}).get("features", []))
            for item in saved["viewers"])
    except (ValueError, KeyError, OSError, TypeError, AttributeError):
        return False


def rediscovers(args, viewers=None):
    """Whether a device this was started for can be found over its VPN instead, once what was
    saved about it no longer holds."""
    return bool(args.udid and args.viewer) and authorized(
        argparse.Namespace(**dict(vars(args), discover=True)), viewers)


class Listing:
    """Whether a device whose VPN is up has named its pairing service, which it does over the VPN
    as long as it trusts a Mac. Only heard from on Wi-Fi: that is where it was measured."""

    def __init__(self, now=time.monotonic):
        self.now, self.since = now, None

    def connected(self):
        self.since = self.now()

    def ended(self):
        self.since = None

    def missing(self, path):
        """True, once a connection, when it has been on Wi-Fi without one for too long."""
        if self.since is None:
            return False
        if "online=true" not in path or "wifi=true" not in path:
            self.since = self.now()
            return False
        if self.now() - self.since < UNLISTED_AFTER:
            return False
        self.since = None
        return True


def pairing_event(kind, detail):
    """What the VPN host says about first-time Xcode pairing, as an event for the status: the
    name and its fields, or None for a line that is not about pairing. The code is the one Apple's
    pairing service on this Mac made; it goes to the status so that it can be read and typed on
    the device."""
    if kind == "pair-offer":
        return ("pairing", dict(state="offered" if detail == "listening" else "withdrawn"))
    if kind == "pair-code":
        code, _, device = detail.partition(" ")
        if not re.fullmatch(r"[0-9]{4,12}", code):
            return None
        fields = dict(state="code", code=code)
        if device.strip():
            fields["name"] = device.strip()[:64]
        return ("pairing", fields)
    if kind in ("pair-complete", "pair-failed", "pair-settled"):
        return ("pairing", dict(state=dict([("pair-complete", "paired"), ("pair-failed", "failed"),
                                            ("pair-settled", "settled")])[kind]))
    if kind == "pair-unavailable":
        return ("pairing", dict(state="unavailable", reason=detail[:200]))
    return None


async def monitor(args):
    parent = os.environ.get("AXE_REMOTE_PARENT", "")
    while True:
        if parent.startswith("bridge:") and parent != f"bridge:{os.getppid()}":
            return
        if not authorized(args):
            event("vpn-revoked")
            return
        await asyncio.sleep(1)


class Fronting:
    """The relay that stays in front of the device for Xcode: kept running for as long as this
    is, and told which route to the device to use."""

    def __init__(self, args, settle=lambda: None):
        self.args, self.route, self.path, self.proc = args, "lan", None, None
        self.record, self.commands, self.expires = None, None, 0
        self.records = None
        self.changed = asyncio.Event()
        # Tells the VPN host that Xcode on this Mac trusts the device, so it offers no pairing.
        self.settle = settle

    def say(self, line):
        if self.commands is not None:
            try:
                self.commands.put_nowait(line)
            except asyncio.QueueFull:
                self.record = None
                self.changed.set()
                event("device-record-rejected", reason="Too many bridge updates.")
            return
        if self.proc and self.proc.returncode is None:
            self.proc.stdin.write((line + "\n").encode())

    def use(self, route):
        self.route = route
        if route == "lan":
            self.path = None
            if self.args.discover:
                self.record = None
                self.changed.set()
        self.say(route)

    def on(self, path):
        """What network the device's VPN says it is on."""
        self.path = path
        self.say(path)

    def discover(self, record):
        if not self.route.startswith("vpn "):
            return
        self.record = record
        if self.records is not None:
            self.records.replace(record)
        self.expires = time.monotonic() + 25
        self.changed.set()

    async def discovering(self):
        # The same Front owns publication and forwarding. Only its input differs: a fresh
        # record from this running VPN, rather than a saved capture and a known device ID.
        from bridge import DeviceRecords, front
        running, changed, settling = None, None, None
        args = argparse.Namespace(udid=None, lan=self.args.lan, port=49151)

        async def settled(records):
            # Apple's daemon has matched the device's record to one Xcode trusts.
            await records.identified.wait()
            self.settle()

        try:
            while True:
                expired = self.record is not None and time.monotonic() >= self.expires
                if expired:
                    self.record = None
                    event("device-discovery-expired")
                if running and (running.done() or self.record is None):
                    finished = running.done()
                    ending = self.record
                    running.cancel()
                    outcome = (await asyncio.gather(running, return_exceptions=True))[0]
                    if isinstance(outcome, RecordStale):
                        # The pairing went while the device's VPN was up, after this session was
                        # settled as paired. Only a new session has the device ask again, so
                        # this ends: started again, it offers the pairing.
                        raise outcome
                    if finished and not isinstance(outcome, asyncio.CancelledError):
                        event("front-stopped", reason=str(outcome) if isinstance(outcome, BaseException) else "Network changed.")
                        if self.record == ending:
                            self.record = None
                    settling.cancel()
                    await asyncio.gather(settling, return_exceptions=True)
                    running, settling, self.commands, self.records = None, None, None, None
                    event("waiting")
                if running is None and self.record is not None:
                    self.records = DeviceRecords(self.record)
                    self.commands = asyncio.Queue(maxsize=16)
                    self.say(self.route)
                    if self.path:
                        self.say(self.path)
                    running = asyncio.create_task(front(args, records=self.records, commands=self.commands,
                                                        viewer=self.args.viewer))
                    settling = asyncio.create_task(settled(self.records))
                self.changed.clear()
                changed = asyncio.create_task(self.changed.wait())
                await asyncio.wait([changed, running] if running else [changed],
                                   timeout=max(0, self.expires - time.monotonic()) if running else None,
                                   return_when=asyncio.FIRST_COMPLETED)
                changed.cancel()
                await asyncio.gather(changed, return_exceptions=True)
                changed = None
        finally:
            for task in (changed, running, settling):
                if task:
                    task.cancel()
                    await asyncio.gather(task, return_exceptions=True)
            self.commands = None
            self.records = None

    async def run(self):
        if self.args.discover:
            await self.discovering()
            return
        while True:
            async with child(sys.executable, "-B", HERE / "bridge.py", "front", self.args.udid,
                             *(("--lan", self.args.lan) if self.args.lan else ()),
                             *(("--rediscover",) if rediscovers(self.args) else ()),
                             stdin=asyncio.subprocess.PIPE, stdout=None) as self.proc:
                self.use(self.route)
                if self.path:
                    self.say(self.path)
                code = await self.proc.wait()
            if code == NOT_PAIRED:
                raise NotPaired("Xcode on this Mac no longer has this device as paired.")
            if code == RECORD_STALE:
                # Without the record, what starts this again finds the device over its VPN, and
                # has it paired from its Settings if it has to be.
                profile_path(self.args.udid).unlink(missing_ok=True)
                raise RecordStale("The device is no longer the one that was saved.")
            event("front-stopped", code=code, action="Starting again.")
            # At once when it stopped to change network; after a pause when it failed.
            await asyncio.sleep(5 if code else 0.5)


async def probe(args, socket):
    async with child(sys.executable, "-B", HERE / "bridge.py", "probe", PHONE, "--port", str(args.probe),
                     "--agent-socket", socket, stdout=None) as proc:
        code = await proc.wait()
        if code:
            raise RuntimeError(f"Xcode bridge exited with code {code}.")


async def sessions(host, args, fronting):
    line = None
    attached = None
    # The device's last report of its network that was written down. It says it again every
    # few seconds in case one was lost, and only the first on a connection and news are kept.
    reported = None
    listing = Listing()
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
            if kind == "disconnected" and fronting:
                fronting.use("lan")
            if kind == "device-record":
                listing.ended()
                # A bridge started for a device Xcode already knows keeps to the record it saved.
                if args.discover and fronting and authorized(args):
                    try:
                        record = device_record(detail)
                    except (ValueError, KeyError, TypeError, UnicodeError) as error:
                        event("device-record-rejected", reason=str(error))
                    else:
                        fronting.discover(record)
                        event("vpn-device-record")
                continue
            pairing = pairing_event(kind, detail)
            if pairing:
                event(pairing[0], **pairing[1])
                continue
            if kind.startswith("pair-") and kind != "pair-relay":
                continue
            path = kind == "developer-service" and detail.startswith("path ")
            if kind in ("connected", "resumed", "disconnected"):
                reported = None
            if kind == "connected" and args.udid:
                listing.connected()
            elif kind in ("resumed", "disconnected"):
                listing.ended()
            if not path or detail != reported:
                event("vpn-" + kind, detail=detail)
            if path:
                reported = detail
            if kind == "connected" and fronting:
                fronting.use("vpn " + detail)
            elif path and fronting:
                fronting.on(detail)
                if listing.missing(detail) and rediscovers(args):
                    fronting.say("unlisted")
            elif kind == "resumed" and fronting:
                # Proof from before the gap says nothing about now.
                fronting.say("check")
            elif kind == "connected" and args.probe is not None:
                if attached:
                    raise RuntimeError("Unexpected second VPN connection.")
                attached = asyncio.create_task(probe(args, detail))
    finally:
        for task in (line, attached):
            if task:
                task.cancel()
                await asyncio.gather(task, return_exceptions=True)


async def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device_id", help="Public ID shown in AXe VPN Agent")
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--udid", help="Paired physical device with a saved Bonjour record. Without it the "
                                       "device is found over its VPN, and paired with Xcode there if it "
                                       "has to be: that needs --viewer")
    action.add_argument("--probe", type=int, help="Check the device's advertised pairing port once")
    parser.add_argument("--lan", help="LAN interface used by Apple's daemon. Without it, the one this Mac "
                                      "reaches the internet through, followed as that changes")
    parser.add_argument("--viewer", help="Require this paired Mirror viewer for the entire session")
    parser.add_argument("--mirror", type=Path, help="Also start this AXe executable with 'remote'")
    args = parser.parse_args()
    args.discover = args.udid is None and args.probe is None
    if not re.fullmatch("[a-f0-9]{64}", args.device_id):
        parser.error("Copy the full device ID from AXe VPN Agent.")
    if args.viewer is not None and not re.fullmatch("[a-f0-9]{64}", args.viewer):
        parser.error("Use the full paired viewer ID.")
    if args.discover and not args.viewer:
        parser.error("Finding the device over its VPN needs --viewer, the paired AXe Mirror device.")
    if args.probe is not None and not 49152 <= args.probe <= 65535:
        parser.error("Use the high TCP port from the pairing record.")
    if args.udid:
        if args.lan is not None and not re.fullmatch(r"en\d+", args.lan):
            parser.error("Use --lan with the name of an Ethernet or Wi-Fi interface.")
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
        # The host ends when its input closes, so it never outlives this, and hears on it when
        # Xcode trusts the device.
        host = await stack.enter_async_context(child(HOST, "serve", args.device_id, "--control",
                                                     stdin=asyncio.subprocess.PIPE))

        def settle(word=b"settled"):
            # "settled" holds for the VPN session under way: the host asks again at the next
            # one, since a pairing can be removed in between.
            if host.returncode is None:
                host.stdin.write(word + b"\n")

        if args.udid:
            # Xcode knows this device already: there is nothing to pair, for as long as this
            # runs. It stops by itself if Xcode forgets the device.
            settle(b"known")
        tasks = []
        if args.mirror:
            mirror = await stack.enter_async_context(child(args.mirror.resolve(), "remote", stdout=None))
            tasks.append(asyncio.create_task(mirror.wait()))
        fronting = Fronting(args, settle) if args.udid or args.discover else None
        if fronting:
            tasks.append(asyncio.create_task(fronting.run()))
        tasks.extend([asyncio.create_task(sessions(host, args, fronting)), asyncio.create_task(monitor(args))])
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
    except NotPaired:
        # A bridge started for a device Xcode knew. Started again it finds the device over its
        # VPN, and has it paired with Xcode from the device's own Settings.
        event("not-paired")
        sys.exit(NOT_PAIRED)
    except RecordStale:
        event("rediscovering")
        sys.exit(RECORD_STALE)
    except (ValueError, OSError, RuntimeError, asyncio.TimeoutError) as error:
        event("error", reason=str(error) or "operation timed out")
        sys.exit(1)
