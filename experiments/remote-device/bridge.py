#!/usr/bin/env python3
"""Mac-only experiment. Keep Apple's paired device tunnel open over a routed VPN."""

import argparse
import asyncio
import json
import os
import re
import signal
import socket
import stat
import sys
import time
from contextlib import AsyncExitStack, closing
from pathlib import Path
from uuid import uuid4

from discovery import (CTL, DNS, LOG_FILTER, NOT_PAIRED, RECORD_STALE, SERVICE, NotPaired, RecordStale,
                       address, capture, child, connection_state, forgotten, info, log_message, look,
                       lookup, output, paired, private_ip, profile_path, remote_record,
                       resolved_device, resolved_instance, save, unresolved, validate)
from discovery import event as say


AGENT_V4 = "10.78.69.2"
AGENT_V6 = "fd78:6178:6500::2"
# For how long, in seconds, what a device's VPN said of its network is gone by. The device says
# it again every 5 (pathRepeat in PacketTunnelProvider.swift), so this is four in a row not heard.
PATH_NEWS = 20
# What Apple's daemon writes when a pairing record on this Mac is removed, from Xcode's Devices
# window or by devicectl (seen on macOS 27 with Xcode 27.3). It does not say whose.
RECORD_REMOVED = "Removing record for peer"
# The lines of Apple's daemon that say where Xcode's tunnel to a device is.
TUNNEL_LOG = ('eventMessage CONTAINS "Sending tunnel establish request"'
              ' OR eventMessage CONTAINS "Got tunnel endpoint"'
              ' OR eventMessage CONTAINS "to identity associated with udid"')
# Its line for an advert that is no device it trusts.
UNRESOLVED_LOG = ' OR eventMessage CONTAINS "to identity nil"'
# Events that are not for the log as they stand. A relay that stays in front checks the device
# often, and says itself when an answer is news.
muted = set()


def event(name, /, **fields):
    if name not in muted:
        say(name, **fields)


def bridge_peer(value):
    return value if value == AGENT_V6 else private_ip(value)


async def vpn_interface(peer):
    route = await output("/sbin/route", "-n", "get", peer)
    match = re.search(r"interface:\s+(utun\d+)\b", route)
    if not match:
        raise RuntimeError("The device address has no utun route. Check the VPN.")
    return match[1]


async def lan_address(interface):
    return private_ip((await output("/usr/sbin/ipconfig", "getifaddr", interface)).strip())


async def home_network(lan=None):
    """The interface this Mac is on its own network through and its address there: the one
    named, else the one it reaches the internet through. None while it has neither."""
    try:
        if lan is None:
            match = re.search(r"interface:\s+(en\d+)\b", await output("/sbin/route", "-n", "get", "default"))
            if not match:
                return None
            lan = match[1]
        return lan, await lan_address(lan)
    except (RuntimeError, ValueError, asyncio.TimeoutError):
        return None


class Moved(Exception):
    """This Mac left the network the relay was started on."""


class AgentSocket:
    name = "agent"

    def __init__(self, peer, path):
        if peer not in (AGENT_V4, AGENT_V6):
            raise ValueError(f"The agent socket requires peer {AGENT_V4} or {AGENT_V6}.")
        self.peer = peer
        if not path.is_absolute():
            raise ValueError("Use an absolute path for --agent-socket.")
        self.path = path
        self.identity = self.inspect()

    def inspect(self):
        directory = self.path.parent.lstat()
        if (not stat.S_ISDIR(directory.st_mode) or directory.st_uid != os.geteuid()
                or stat.S_IMODE(directory.st_mode) != 0o700):
            raise RuntimeError("Use a private agent directory owned by this user with mode 0700.")
        endpoint = self.path.lstat()
        if not stat.S_ISSOCK(endpoint.st_mode) or endpoint.st_uid != os.geteuid():
            raise RuntimeError("Use a UNIX socket owned by this user.")
        return directory.st_dev, directory.st_ino, endpoint.st_dev, endpoint.st_ino

    async def check(self):
        if self.inspect() != self.identity:
            raise RuntimeError("The agent socket changed. Restart the bridge.")

    async def connect(self, port):
        await self.check()
        reader, writer = await asyncio.open_unix_connection(self.path)
        try:
            await self.check()
            # The original socket protocol accepts nonzero IPv4 ports only.
            prefix = b"\x00\x00" if self.peer == AGENT_V6 else b""
            writer.write(prefix + port.to_bytes(2, "big"))
            await writer.drain()
            reply = await reader.read(1)
            if not reply:
                raise RuntimeError("The agent closed before confirming the TCP connection.")
            if reply == b"\x02":
                raise asyncio.TimeoutError(f"TCP connection to the device timed out on port {port}.")
            if reply == b"\x03":
                raise ConnectionRefusedError(f"The device refused TCP on port {port}.")
            if reply != b"\x00":
                raise ConnectionError(f"The VPN stack could not open TCP port {port}.")
            return reader, writer
        except BaseException:
            writer.close()
            raise


class NetworkRoute:
    def __init__(self, peer, interface):
        self.peer, self.name = peer, interface

    async def check(self):
        if self.name and await vpn_interface(self.peer) != self.name:
            raise RuntimeError("VPN route changed. Restart on a trusted network.")

    async def connect(self, port):
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            sock.setblocking(False)
            if self.name:
                # IP_BOUND_IF in the macOS SDK netinet/in.h. Fail if the VPN route goes away.
                sock.setsockopt(socket.IPPROTO_IP, 25, socket.if_nametoindex(self.name))
            await asyncio.get_running_loop().sock_connect(sock, (self.peer, port))
            return await asyncio.open_connection(sock=sock)
        except BaseException:
            sock.close()
            raise


class LanRoute:
    """Straight to the device on the Mac's own network, for as long as it is on it."""
    name = "lan"

    def __init__(self):
        self.peer = None

    async def check(self):
        pass

    async def connect(self, port):
        if not self.peer:
            raise ConnectionRefusedError("The device has not been seen on this network.")
        return await asyncio.wait_for(asyncio.open_connection(self.peer, port), 4)


async def guard_routes(relay, lan):
    while True:
        await asyncio.sleep(3)
        if await lan_address(lan) != relay.host:
            raise RuntimeError("LAN address changed. Restart on a trusted network.")
        await relay.route.check()


async def apple_client(host, source, port):
    # Match the client's side of the local TCP connection, not the server's socket.
    rows = await output("/usr/bin/nettop", "-L", "1", "-m", "tcp", "-n", "-x",
                        "-p", "remotepairingd", "-J", "state", timeout=3)
    return f"tcp4 {host}:{source}<->{host}:{port},Established," in rows.splitlines()


class Relay:
    def __init__(self, host, route, pending_instance=None):
        self.host, self.route = host, route
        self.opening = None
        self.pending_instance = pending_instance
        self.identified = asyncio.Event()
        self.control_ready = asyncio.Event()
        self.control_ready.set()
        self.listeners = {}
        self.connections = set()
        self.received = {}
        self.moved = 0
        self.errors = []
        self.control = None
        # Where the phone's pairing service may be listening, the likeliest first. The phone
        # takes a new port whenever that service restarts, so a saved one goes stale.
        self.ports = []
        self.adverts = set()
        # Set by a relay that stays in front of the device: the route for the Mac's own network,
        # what holds Xcode's connection until the device answers, and every connection in hand.
        self.home = None
        self.gate = None
        self.live = []
        # The advert Apple's daemon matched to the device last. It dials that one next.
        self.newest = None
        # Whether it has matched the relay's own advert to the device since this started, and
        # whether it has said of that advert that it is no device it trusts.
        self.recognised = asyncio.Event()
        self.refused = asyncio.Event()

    async def listen(self, local, remote, kind):
        def accept(reader, writer):
            task = asyncio.create_task(self.forward(reader, writer, remote, kind))
            self.connections.add(task)
            task.add_done_callback(self.connections.discard)

        # The control port is this bridge's own: take it at once after a restart, where the last
        # bridge's closed connections would otherwise hold it for half a minute.
        server = await asyncio.start_server(accept, self.host, local, reuse_address=kind == "control")
        number = server.sockets[0].getsockname()[1]
        self.listeners[number] = server
        return number

    async def forward(self, reader, writer, remote, kind):
        client, source = writer.get_extra_info("peername")
        port = writer.get_extra_info("sockname")[1]
        upstream = None
        tasks = []
        entry = None
        head = b""
        try:
            if client != self.host:
                return
            if kind != "probe" and not await apple_client(self.host, source, port):
                event("unverified-client", port=port)
                return
            if self.pending_instance:
                await asyncio.wait_for(self.identified.wait(), 8)
            if kind == "control" and not self.control_ready.is_set():
                event("control-waiting", port=port)
                await self.control_ready.wait()
                if reader.at_eof():
                    return
            if kind == "control" and self.gate:
                head = await self.gate(reader)
                if head is None:
                    return
            if self.pending_instance:
                await asyncio.wait_for(self.identified.wait(), 8)
            route = self.route
            if kind == "control" and self.opening is not None:
                device, upstream = self.opening
                self.opening = None
                if device.at_eof():
                    raise ConnectionError("The phone closed the reserved connection.")
            else:
                if kind == "control":
                    remote = self.ports[0]
                device, upstream = await asyncio.wait_for(route.connect(remote), 8)
            if kind != "probe":
                event("forwarding", channel=kind, port=remote, via=route.name)
                entry = dict(kind=kind, route=route, writer=writer)
                self.live.append(entry)
            if kind == "tunnel":
                self.received[writer] = 0
            if head:
                upstream.write(head)

            async def copy(src, dst):
                while True:
                    chunk = await src.read(65536)
                    if not chunk:
                        return
                    if kind == "tunnel":
                        self.moved += len(chunk)
                        if src is device:
                            self.received[writer] += len(chunk)
                    dst.write(chunk)
                    await dst.drain()

            tasks = [asyncio.create_task(copy(reader, upstream)),
                     asyncio.create_task(copy(device, writer))]
            done, _ = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
            for task in done:
                task.result()
        except (OSError, RuntimeError, asyncio.TimeoutError) as exc:
            reason = str(exc) or "timeout"
            if kind == "probe":
                self.errors.append(exc)
            else:
                event("connection-ended", channel=kind, reason=reason)
        finally:
            for task in tasks:
                task.cancel()
            if entry:
                self.live.remove(entry)
            if upstream:
                upstream.close()
                self.received.pop(writer, None)
            writer.close()
            await asyncio.gather(*tasks, return_exceptions=True)

    def held(self, kind, route=None, other=None):
        """Xcode's connections of one kind, on one route or on any but one."""
        return [entry for entry in self.live if entry["kind"] == kind
                and (route is None or entry["route"] is route)
                and (other is None or entry["route"] is not other)]

    def prefer(self, port):
        if self.ports[:1] != [port]:
            self.ports[:] = [port] + [other for other in self.ports if other != port]
            return True
        return False

    async def learn(self, instance):
        found = await lookup(instance)
        if not found:
            return
        port, name = found
        if self.prefer(port):
            event("live-port", port=port)
        if self.home:
            where = await address(name)
            if where and where != self.home.peer:
                self.home.peer = where
                event("live-address")

    async def window(self, port):
        # The log can arrive after the first SYN. Keep the next few assignments ready.
        desired = range(port, min(65536, port + 9))
        for number in list(self.listeners):
            if number != self.control and number not in desired:
                self.listeners.pop(number).close()
        for number in desired:
            if number not in self.listeners:
                try:
                    await self.listen(number, number, "tunnel")
                except OSError:
                    event("port-busy", port=number)

    async def close(self):
        if self.opening is not None:
            self.opening[1].close()
            self.opening = None
        for server in self.listeners.values():
            server.close()
        for server in self.listeners.values():
            await server.wait_closed()
        for task in self.connections:
            task.cancel()
        await asyncio.gather(*self.connections, return_exceptions=True)


async def hello(reader, writer, version):
    # Only the initial protocol negotiation. Never send a pairing request or any keys.
    options = dict(wireProtocolVersion=version, hostOptions=dict(attemptPairVerify=True))
    request = {"_0": {"handshake": {"_0": options}}}
    message = {"plain": {"_0": {"request": request}}}
    data = json.dumps(dict(message=message, originatedBy="host", sequenceNumber=0)).encode()
    writer.write(b"RPPairing" + len(data).to_bytes(2, "big") + data)
    await writer.drain()
    if await reader.readexactly(9) != b"RPPairing":
        raise ValueError("Expected an Apple RemotePairing response.")
    length = int.from_bytes(await reader.readexactly(2), "big")
    reply = json.loads(await reader.readexactly(length))
    response = reply["message"]["plain"]["_0"]["response"]["_1"]["handshake"]["_0"]
    allows = response["deviceOptions"].get("allowsIncomingTunnelConnections")
    event("handshake", version=response["wireProtocolVersion"], allowsTunnel=allows)
    if allows is False:
        raise RuntimeError("The device reports that it does not accept incoming tunnels.")


async def probe(route, port, version):
    relay = Relay("127.0.0.1", route)
    try:
        local = await relay.listen(0, port, "probe")
        reader, writer = await asyncio.open_connection(relay.host, local)
        with closing(writer):
            await asyncio.wait_for(hello(reader, writer, version), 12)
    except asyncio.IncompleteReadError as exc:
        if relay.errors:
            raise relay.errors[0] from exc
        raise RuntimeError("RemotePairing closed the socket.") from exc
    finally:
        await relay.close()


async def wait_for_wifi(route, ports, version):
    # Start while CoreDevice still sees an offline phone. Publish as soon as the
    # advertised service accepts a real handshake, before the ordinary LAN path wins.
    # `ports` grows while this waits: the phone's own advert, once it is back on the
    # Mac's Wi-Fi, names the port it listens on now. Returns the one that answered.
    event("waiting-for-wifi", port=ports[0])
    deadline = time.monotonic() + 180
    while time.monotonic() < deadline:
        for port in list(ports):
            try:
                await probe(route, port, version)
                return port
            except (ConnectionError, asyncio.TimeoutError):
                pass
        await asyncio.sleep(0.25 if isinstance(route, AgentSocket) else 1)
    raise RuntimeError("RemotePairing did not answer within three minutes.")


async def watch(proc, udid, relay, own, identity=None, removed=None):
    # A relay that stays in front listens on the port of every tunnel to the device, the ones
    # made straight to it too: a connection added to a tunnel later comes to that same port.
    where = r".*" if relay.home else re.escape(relay.host) + r"(?:%\w+)?"
    endpoint = re.compile(r"tunnel-\d+: Got tunnel endpoint: '" + where + r"[.:](\d+)'")
    deadline = 0
    async for line in proc.stdout:
        msg = log_message(line)
        if removed is not None and RECORD_REMOVED in msg:
            removed()
        if identity is not None:
            udid, own = identity(msg)
            if udid is None:
                continue
        elif relay.pending_instance:
            resolved = resolved_device(msg, relay.pending_instance)
            if resolved is not None:
                if resolved != udid:
                    raise ValueError("Apple matched the supplied record to a different device.")
                if not relay.identified.is_set():
                    event("identity-matched")
                    relay.identified.set()
        live = resolved_instance(msg, udid)
        if live:
            relay.newest = live
        if live and live == own:
            relay.recognised.set()
        elif unresolved(msg, own):
            relay.refused.set()
        if identity is None and live and live != own and live not in relay.adverts:
            relay.adverts.add(live)
            task = asyncio.create_task(relay.learn(live))
            relay.connections.add(task)
            task.add_done_callback(relay.connections.discard)
        if "Sending tunnel establish request" in msg:
            deadline = time.monotonic() + 10 if f"({udid})" in msg else 0
        match = endpoint.search(msg)
        if match and time.monotonic() < deadline:
            port = int(match[1])
            if 49152 <= port <= 65535:
                event("endpoint", port=port)
                await relay.window(port)
    raise RuntimeError("Apple tunnel log stream stopped.")


async def hold(udid):
    while True:
        async with child(*CTL, "notification", "observe", "--device", udid,
                         "--name", "com.cameroncooke.axe.tunnel-hold", "--session-timeout",
                         "120", "-t", "130", "-q", stdout=asyncio.subprocess.DEVNULL) as proc:
            await proc.wait()
        await asyncio.sleep(1)


class Wired(Exception):
    """CoreDevice is using the cable, which no relay stands in front of."""


async def proven(udid, device, relay, route=None):
    """Say "ready" and return true once a live read of the device moves bytes through the relay,
    on any route or on the one given."""
    current, conn = await paired(udid)
    if current != device:
        raise ValueError("CoreDevice changed identity. Stopping.")
    if conn.get("transportType") == "wired":
        raise Wired()
    # What CoreDevice calls the transport is not the test: bytes arriving through this
    # relay during a live read are.
    writers = [entry["writer"] for entry in relay.held("tunnel", route)]
    if conn.get("state") == "connected" and conn.get("tunnelIPAddressString") and writers:
        before = {writer: relay.received.get(writer, 0) for writer in writers}
        lock = await info(udid, "lockState")
        if lock["deviceIdentifier"] != device:
            raise ValueError("Unexpected device in live lock state.")
        for writer, count in before.items():
            if relay.received.get(writer, 0) > count:
                port = writer.get_extra_info("sockname")[1]
                event("ready", port=port, received=relay.received[writer],
                      passcodeRequired=lock.get("passcodeRequired"),
                      unlockedSinceBoot=lock.get("unlockedSinceBoot"))
                return True
    return False


async def monitor(udid, device, relay):
    await relay.control_ready.wait()
    started = time.monotonic()
    while True:
        ready = False
        try:
            ready = await proven(udid, device, relay)
        except Wired:
            raise ValueError("CoreDevice selected USB. Stopping.") from None
        except (RuntimeError, asyncio.TimeoutError) as exc:
            event("read-failed", reason=str(exc) or "timeout")
        if not ready:
            if time.monotonic() - started > 90:
                raise RuntimeError("No verified tunnel for 90 seconds. Check Wi-Fi, VPN and capture.")
            event("waiting")
        else:
            started = time.monotonic()
        await asyncio.sleep(20 if ready else 3)


async def meter(relay):
    # Say when Xcode starts and stops moving real data, for the status to show. The tunnel's
    # own keep-alives are a few hundred bytes; an install or a debug session is far more.
    busy, before = False, relay.moved
    while True:
        await asyncio.sleep(2)
        now = relay.moved - before > 32768
        before = relay.moved
        if now != busy:
            busy = now
            event("traffic", busy=busy)


async def serve(args, route):
    saved = profile_path(args.udid)
    device, conn = await paired(args.udid)
    if args.record:
        profile = remote_record(args.record)
    else:
        if not saved.exists():
            raise ValueError("Run capture on shared Wi-Fi or supply --record from the remote device.")
        profile = json.loads(saved.read_text())
        if profile["udid"] != args.udid or profile["device"] != device:
            raise ValueError("CoreDevice identity changed. Capture again.")
    version = validate(profile)
    if conn.get("state") != "unavailable":
        raise ValueError("Disconnect USB and leave the Mac's LAN. CoreDevice already sees this device.")
    host = await lan_address(args.lan)
    # With a pinned VPN peer and a locally captured record, let the Mac discover
    # the relay before Wi-Fi returns. Forward only after Apple's service responds.
    early = args.wait_for_wifi and isinstance(route, AgentSocket) and not args.record
    if args.wait_for_wifi and not early:
        await wait_for_wifi(route, [profile["port"]], version)
    elif not early and not args.hold_first_open:
        await probe(route, profile["port"], version)
    if await lan_address(args.lan) != host:
        raise RuntimeError("The LAN address changed. Check the Mac's interfaces.")
    await route.check()
    relay = Relay(host, route, profile["instance"] if args.record else None)
    relay.ports = [profile["port"]]
    if early:
        relay.control_ready.clear()
    async with AsyncExitStack() as stack:
        stack.push_async_callback(relay.close)
        if args.hold_first_open:
            # Let the phone finish the cellular transition before Xcode's timer starts.
            event("opening-requested", port=profile["port"])
            relay.opening = await asyncio.wait_for(route.connect(profile["port"]), 56)
            event("tcp-open")
            await route.check()
            if await lan_address(args.lan) != host:
                raise RuntimeError("The LAN address changed during the opening.")
            if relay.opening[0].at_eof():
                raise ConnectionError("The phone closed the TCP connection before publication.")
        # Keep the control listener below the dynamic range used by Apple tunnels.
        relay.control = await relay.listen(49151, profile["port"], "control")
        predicate = LOG_FILTER + " AND (" + TUNNEL_LOG + ")"
        logs = await stack.enter_async_context(child(
            "/usr/bin/log", "stream", "--style", "ndjson", "--predicate", predicate))
        # Publish on the loopback interface, never on the network. Apple's daemon finds the
        # record there as it does one from the network, and connects to the relay from the
        # relay's own address. A record published on Wi-Fi or Ethernet is heard back on the
        # other when a Mac is on both: the daemon then picks either, and a connection that
        # starts on one interface for the other's address never completes (seven SYNs, no
        # answer). The local-only pseudo-interface is not an option: the daemon does not see it.
        advert = await stack.enter_async_context(child(
            DNS, "-i", "lo0", "-P", profile["instance"], SERVICE, "local.",
            str(relay.control), "axe-" + uuid4().hex + ".local.", host, *profile["txt"],
            stdout=asyncio.subprocess.DEVNULL))
        event("advertising", interface="lo0", address=host, vpn=route.name, port=relay.control)
        tasks = [asyncio.create_task(coro) for coro in (
            watch(logs, args.udid, relay, profile["instance"]), advert.wait(), hold(args.udid),
            monitor(args.udid, device, relay), guard_routes(relay, args.lan), meter(relay))]
        try:
            if early:
                port = await wait_for_wifi(route, relay.ports, version)
                relay.prefer(port)
                if port != profile["port"]:
                    save(dict(profile, port=port))
                await route.check()
                if await lan_address(args.lan) != host:
                    raise RuntimeError("The LAN address changed while waiting.")
                relay.control_ready.set()
            done, _ = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
            for task in done:
                task.result()
            raise RuntimeError("Bonjour publication stopped.")
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)


class Advert:
    """The relay's advert for the device, on the loopback interface only."""

    def __init__(self, profile, host, port):
        self.host, self.port = host, port
        self.configure(profile)
        self.proc = None
        self.lock = asyncio.Lock()

    def configure(self, profile):
        # What the daemon's log calls the advert: the identifier in its record, whatever the
        # service is named (measured: three names in a row, one identifier logged each time).
        self.own = next((item.split("=", 1)[1] for item in profile["txt"]
                         if item.startswith("identifier=")), profile["instance"])
        self.tail = (self.host, *profile["txt"])

    async def start(self):
        # A service name of its own each time. The daemon notices a new name within a second
        # or so, every time; the same name put back is noticed once and then ignored.
        return await asyncio.create_subprocess_exec(
            DNS, "-i", "lo0", "-P", str(uuid4()).upper(), SERVICE, "local.", str(self.port),
            "axe-" + uuid4().hex + ".local.", *self.tail,
            stdin=asyncio.subprocess.DEVNULL, stdout=asyncio.subprocess.DEVNULL,
            stderr=asyncio.subprocess.DEVNULL, start_new_session=True)

    async def publish(self):
        self.proc = await self.start()

    async def withdraw(self):
        proc, self.proc = self.proc, None
        await self.stop(proc)

    @staticmethod
    async def stop(proc):
        if proc and proc.returncode is None:
            proc.terminate()
            await proc.wait()

    async def renew(self, relay):
        """Make this the advert the daemon matched last, which is the one it dials when its
        connection ends. The new one goes up before the old one comes down, so the device is
        never without it. True once the daemon has it."""
        async with self.lock:
            return await self.renew_locked(relay)

    async def renew_locked(self, relay):
        for _ in range(3):
            old, relay.newest = self.proc, None
            try:
                self.proc = await self.start()
                for _ in range(15):
                    await asyncio.sleep(0.2)
                    if relay.newest:
                        break
            finally:
                await self.stop(old)
            if relay.newest == self.own:
                return True
        return False


class DeviceRecords:
    """One latest record for a bound VPN session; updates never queue stale records."""

    def __init__(self, record):
        self.record, self.revision = record, 1
        self.changed = asyncio.Event()
        self.identified = asyncio.Event()

    def replace(self, record):
        if record != self.record:
            self.record = record
            self.revision += 1
            self.identified.clear()
            self.changed.set()


class Front:
    """Stand in front of the device for Xcode all the time: over the Mac's own network while the
    VPN is off, and over the VPN from the moment it connects. Xcode's tunnel is moved from one
    to the other while it stays open, so the device can then leave the network."""

    def __init__(self, udid, device, version, relay, advert, profile=None, viewer=None,
                 records=None, revision=0):
        self.udid, self.device, self.version = udid, device, version
        self.relay, self.advert = relay, advert
        self.bootstrap = profile is not None
        self.profile, self.viewer = profile, viewer
        self.records, self.revision = records, revision
        self.session = []
        # Connections from Xcode that are held until the device answers.
        self.pending = 0
        # When the route in use began, and how many rounds of asking the device on it have
        # gone unanswered since it last answered.
        self.since, self.misses = time.monotonic(), 0
        # What the device's VPN says it is on: "wifi", "cellular", "offline", or None when it
        # has not said (an AXe Mirror from before it did).
        self.path = None
        # When it last said so. It says it again every few seconds, so one not heard for a
        # while is no longer news: the link may be stalled, or the device asleep.
        self.heard = 0.0
        # Whether the device has mobile data to fall back on: False only when it says it has
        # none, which is when asking it to turn Wi-Fi off would leave it with no network.
        self.mobile = None
        self.nudge = asyncio.Event()
        # Apple's daemon said it removed a pairing record: perhaps this device's.
        self.removed = asyncio.Event()
        relay.gate = self.gate

    async def updating(self):
        while True:
            await self.records.changed.wait()
            async with self.advert.lock:
                self.records.changed.clear()
                record = self.records.record
                self.revision = self.records.revision
                self.version = validate(record)
                self.profile = record
                self.advert.configure(record)
                self.relay.pending_instance = record["instance"]
                self.relay.ports[:] = [record["port"]]
                self.nudge.set()
                # Only discovery changes. Existing control and tunnel sockets stay open.
                noticed = await self.advert.renew_locked(self.relay)
                event("front", state="record-updated", revision=self.revision, advertNoticed=noticed)

    def identify(self, message):
        own = self.advert.own
        if self.revision == self.records.revision:
            udid = resolved_device(message, own)
            if udid is not None:
                profile_path(udid)
                if self.udid is not None and udid != self.udid:
                    raise ValueError("Apple matched the supplied record to a different device.")
                self.udid = udid
                self.relay.newest = own
                if not self.records.identified.is_set():
                    self.records.identified.set()
                    event("identity-matched", udid=udid, revision=self.revision)
        return self.udid, own

    async def answering(self):
        """Return once the device's pairing service answers on the route in use."""
        relay = self.relay
        while True:
            if self.bootstrap:
                await self.records.identified.wait()
            revision = self.revision
            route = relay.route
            for port in list(relay.ports):
                try:
                    await probe(route, port, self.version)
                except (OSError, RuntimeError, ValueError, KeyError, asyncio.TimeoutError):
                    continue
                if self.bootstrap and revision != self.records.revision:
                    break
                relay.prefer(port)
                if route is relay.route:
                    self.misses = 0
                    return
            self.misses += 1
            # Often at first, then seldom: a device on mobile data refuses every one, and each
            # one costs it a little. A change of network on the device asks again at once.
            try:
                await asyncio.wait_for(self.nudge.wait(), 1 if self.misses < 30 else 10)
            except asyncio.TimeoutError:
                pass
            self.nudge.clear()

    async def gate(self, reader):
        """Hold Xcode's connection until the device answers. What Xcode sent meanwhile, or None
        once it has stopped waiting. What a wait means for the person is for report to say:
        a held connection alone says nothing about the device's network."""
        answer = asyncio.create_task(self.answering())
        head = b""
        self.pending += 1
        try:
            while True:
                read = asyncio.create_task(reader.read(65536))
                await asyncio.wait({answer, read}, timeout=2, return_when=asyncio.FIRST_COMPLETED)
                read.cancel()
                chunk = (await asyncio.gather(read, return_exceptions=True))[0]
                if isinstance(chunk, bytes):
                    if not chunk:
                        return None
                    head += chunk
                if answer.done():
                    answer.result()
                    return head
        finally:
            self.pending -= 1
            answer.cancel()
            await asyncio.gather(answer, return_exceptions=True)

    async def beckon(self):
        """Keep the relay's advert the one the daemon matched last.

        The daemon watches the address of a control connection and, for one that runs through
        this relay, gives it up after about 39 seconds: the address is this Mac's own, which
        answers no ARP request (CUNetLinkManager, "Unknown -> Unreachable"). It then dials the
        advert it matched last. While that is the relay's it comes straight back; when it is
        the device's own, Xcode goes to the device directly and the relay is no longer in
        front. So the relay's advert is renewed whenever the device's own was matched after
        it, and now and then while Xcode is nowhere to be seen."""
        relay, last = self.relay, 0
        while True:
            await asyncio.sleep(2)
            theirs = relay.newest not in (None, self.advert.own)
            idle = not relay.held("control") and not self.pending
            quiet = time.monotonic() - last
            if (theirs and quiet > 10) or (idle and quiet > 60):
                took = await self.advert.renew(relay)
                last = time.monotonic()
                if theirs:
                    event("front", state="advert-renewed" if took else "advert-unnoticed")

    async def move(self):
        """Carry Xcode's connections over to the route in use, with its tunnel left open."""
        relay = self.relay
        while True:
            await asyncio.sleep(0.5)
            route = relay.route
            controls = relay.held("control", other=route)
            if controls:
                await self.answering()
                if route is not relay.route:
                    continue
                took = await self.advert.renew(relay)
                event("front", state="moving", via=route.name, advertNoticed=took)
                for entry in relay.held("control", other=route):
                    entry["writer"].close()
                for _ in range(60):
                    await asyncio.sleep(0.2)
                    if relay.held("control", route):
                        break
                else:
                    event("front", state="lost", reason="Xcode did not come back to the relay.")
            # The daemon adds a connection to the tunnel each time it comes back to the relay,
            # which is every 39 seconds or so. The tunnel goes on using the one it had, so the
            # later ones on this route are closed and nothing moves. Connections on another
            # route go once one on this route carries data: that is the move.
            tunnels = relay.held("tunnel")
            carrying = [entry for entry in tunnels if entry["route"] is route
                        and relay.received.get(entry["writer"], 0) > 0]
            stale = [entry for entry in tunnels if carrying and entry is not carrying[0]
                     and (entry["route"] is not route or entry in carrying)]
            if stale:
                await asyncio.sleep(0.5)
                for entry in stale:
                    entry["writer"].close()
                if any(entry["route"] is not route for entry in stale):
                    event("front", state="moved", via=route.name)

    async def report(self, resumed=False):
        """While the VPN is up: say when Xcode's tunnel is proven through it. Until then say
        that Xcode is connecting, and ask the person for something only on evidence that it
        is needed:

        - Xcode waits at the relay, the device refuses it, and the device says it is on
          mobile data: it has to join a Wi-Fi network, any one.
        - Xcode is not at the relay and CoreDevice still has the device by cable or on this
          network: that path has to go before Xcode comes to the relay.

        What is not known is not turned into an instruction."""
        relay, route = self.relay, self.relay.route
        # The relay already stands between Xcode and the device: nothing for the person to do.
        quiet = not resumed and bool(relay.held("control") or relay.held("tunnel"))
        going = "moving" if quiet else "connecting"
        told, was_ready, lost, direct, asked, gone = None, False, 0, 0, False, 0

        def tell(name, **fields):
            nonlocal told
            if (name, fields) != told:
                told = (name, fields)
                event(name, **fields)

        tell(going)
        while True:
            if self.bootstrap:
                await self.records.identified.wait()
            revision = self.revision
            ready, wired, unread = False, False, False
            try:
                if self.device is None:
                    self.device, _ = await paired(self.udid)
                ready = await proven(self.udid, self.device, relay, route)
            except Wired:
                wired = True
            except NotPaired:
                unread = True
            except (RuntimeError, asyncio.TimeoutError) as exc:
                unread = True
                if was_ready and lost:
                    event("read-failed", reason=str(exc) or "timeout")
            # A relay started for a device Xcode knew has nothing to offer one it has since
            # forgotten: Xcode will not come for it. This stops, and whoever started it starts
            # the kind that has the device paired from its Settings. Two looks, because
            # CoreDevice's list can be a moment behind. The list is read once a round at most.
            seen = await look(self.udid) if unread and not self.bootstrap else None
            if seen and seen[1]:
                gone += 1
                if gone >= 2:
                    raise NotPaired("Xcode on this Mac no longer has this device as paired.")
            else:
                gone = 0
            if ready:
                if self.bootstrap and (revision != self.records.revision
                                       or not self.records.identified.is_set()):
                    continue
                if self.profile is not None:
                    save(dict(self.profile, udid=self.udid, device=self.device, viewer=self.viewer))
                    self.profile = None
                    event("device-discovered", udid=self.udid, viewer=self.viewer)
                told, was_ready, lost, direct, asked = None, True, 0, 0, False
                await asyncio.sleep(20)
                continue
            if was_ready:
                # One read that fails is not a lost device: Xcode's control connection is
                # remade every 39 seconds, and a read can fall on that moment.
                lost += 1
                if lost < 2:
                    await asyncio.sleep(3)
                    continue
                if lost == 2:
                    event("waiting")
                    going = "connecting"
            here = relay.held("control", route) or relay.held("tunnel", route)
            if wired:
                direct += 1
                if direct >= 2:
                    asked = True
                    tell("waiting-for-local-disconnect", udid=self.udid, path="usb")
            elif here or self.pending:
                direct = 0
                waited = time.monotonic() - self.since
                if here or self.misses < 3 or waited < 8:
                    tell(going)
                elif self.network() == "cellular":
                    tell("needs-wifi")
                elif waited > (30 if self.network() else 12):
                    tell("not-answering", path=self.network() or "unknown")
                else:
                    tell(going)
            else:
                # Xcode is not at the relay. Either it still has the device another way, or it
                # has not dialled yet.
                listed = (seen or await look(self.udid))[0]
                state = listed.get("state")
                if state and state != "unavailable":
                    # CoreDevice goes on listing a device for a moment after it has gone, so
                    # one look is not taken for a path.
                    direct += 1
                    wired = listed.get("transportType") == "wired"
                    if direct >= 2 and self.mobile is False and not wired:
                        # Xcode has the device on this network, and the device has no mobile
                        # data: nothing to ask. On its next Wi-Fi network Xcode comes to the
                        # relay by itself.
                        tell("direct")
                    elif direct >= 2:
                        asked = True
                        tell("waiting-for-local-disconnect", udid=self.udid, path="usb" if wired else "wifi")
                elif state == "unavailable":
                    direct = 0
                    tell("waiting-for-wifi", udid=self.udid) if asked else tell(going)
                else:
                    tell(going)
            await asyncio.sleep(3)

    async def use(self, route):
        for task in self.session:
            task.cancel()
        await asyncio.gather(*self.session, return_exceptions=True)
        away = route is not self.relay.home
        self.relay.route = route
        self.since, self.misses = time.monotonic(), 0
        if not away:
            self.path = self.mobile = None
        event("front", state="route", via=route.name)
        jobs = [self.report(), self.holding()] if away else []
        self.session = [asyncio.create_task(job) for job in jobs]

    async def holding(self):
        if self.bootstrap:
            await self.relay.identified.wait()
        await hold(self.udid)

    def network(self):
        """What the device's VPN says it is on, for as long as that is news. A report that is
        old is not turned into an instruction: a device that has since joined a Wi-Fi network,
        over a link that lost or held up its saying so, must not go on being asked to."""
        return self.path if time.monotonic() - self.heard < PATH_NEWS else None

    async def recheck(self):
        """The VPN came back after a gap. What was proven before it says nothing about now."""
        if self.relay.route is self.relay.home or not self.session:
            return
        self.session[0].cancel()
        await asyncio.gather(self.session[0], return_exceptions=True)
        self.since, self.misses = time.monotonic(), 0
        self.session[0] = asyncio.create_task(self.report(resumed=True))

    async def commands(self, commands=None):
        """What the server says, a line at a time: which route to use ("vpn" with the agent's
        socket once the device's VPN is connected, "lan" once it is not), what network the
        device's VPN says it is on ("path"), and that the VPN came back after a gap
        ("check")."""
        if commands is None:
            loop = asyncio.get_running_loop()
            lines = asyncio.StreamReader()
            await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(lines), sys.stdin)
        while True:
            line = await commands.get() if commands is not None else (await lines.readline()).decode()
            if not line:
                raise RuntimeError("The server closed the bridge's input.")
            word, _, rest = line.strip().partition(" ")
            if word == "vpn":
                await self.use(AgentSocket(AGENT_V4, Path(rest)))
            elif word == "lan":
                if self.bootstrap:
                    raise RuntimeError("Developer VPN session ended.")
                await self.use(self.relay.home)
            elif word == "path":
                # From the device's own VPN: "online=true wifi=false cellular=true".
                said = dict(part.split("=", 1) for part in rest.split() if "=" in part)
                path = ("offline" if said.get("online") == "false" else
                        "wifi" if said.get("wifi") == "true" else
                        "cellular" if said.get("cellular") == "true" else "other")
                mobile = {"true": True, "false": False}.get(said.get("mobile"))
                # The device says this again every few seconds. Only a change of network is a
                # reason to ask it again at once: each asking costs a device on mobile data.
                news = (path, mobile) != (self.path, self.mobile)
                self.path, self.mobile, self.heard = path, mobile, time.monotonic()
                if news:
                    self.nudge.set()
            elif word == "check":
                await self.recheck()
            elif word == "unlisted" and not self.relay.held("tunnel"):
                # The device is on Wi-Fi with its VPN up and has no pairing service to name: it
                # trusts no Mac, whatever Xcode's list says.
                raise RecordStale("The device no longer has a pairing with this Mac.")

    async def watching(self, logs):
        """First what Apple's daemon said before this started: the device's live adverts, and
        the port of a tunnel it already has. Then what it says from here on."""
        relay, own = self.relay, self.advert.own
        if self.bootstrap:
            # The same stream keeps learning tunnel ports while the advert changes.
            await watch(logs, self.udid, relay, own, identity=self.identify, removed=self.removed.set)
            return
        predicate = LOG_FILTER + " AND (" + TUNNEL_LOG + ")"
        try:
            rows = await output("/usr/bin/log", "show", "--last", "60m", "--style", "ndjson",
                                "--predicate", predicate, timeout=90)
        except (RuntimeError, asyncio.TimeoutError):
            rows = ""
        mine, port, seen = False, None, []
        for line in rows.encode().splitlines():
            msg = log_message(line)
            live = resolved_instance(msg, self.udid)
            relay.newest = live or relay.newest
            if live and live != own:
                seen = [other for other in seen if other != live] + [live]
            if "Sending tunnel establish request" in msg:
                mine = f"({self.udid})" in msg
            match = re.search(r"tunnel-\d+: Got tunnel endpoint: '.*[.:](\d+)'", msg)
            if match and mine and 49152 <= int(match[1]) <= 65535:
                port = int(match[1])
        for live in reversed(seen[-4:]):
            if not relay.home.peer:
                relay.adverts.add(live)
                await relay.learn(live)
        if port:
            event("endpoint", port=port)
            await relay.window(port)
        await watch(logs, self.udid, relay, own, removed=self.removed.set)

    async def parting(self):
        """Stops this relay when the device is removed from Xcode while its VPN is off, which
        nothing else here would notice until the VPN connected: the device would then be put
        through a restart at the moment it arrived. Apple's daemon says when it removes a
        record, not whose, so Xcode's own list is asked: two looks, as in report."""
        while True:
            await self.removed.wait()
            self.removed.clear()
            for wait in (1, 3):
                await asyncio.sleep(wait)
                if not await forgotten(self.udid):
                    break
            else:
                raise NotPaired("Xcode on this Mac no longer has this device as paired.")

    async def losing(self, patience=5):
        """Stops this relay when a device found over its VPN stops being one Xcode trusts while
        that VPN is up. Seen when AXe Mirror was deleted and installed again: the device refused
        the pairing this Mac had, and Apple's daemon removed its own half at once. The session
        had been settled as paired a moment before, so the device was offered no pairing and
        Xcode never came. Apple's daemon says when it removes a record, not whose, so the
        device's advert is put up again: a daemon that still trusts the device matches it within
        a moment, and one that says nothing is not evidence."""
        relay = self.relay
        while True:
            await self.removed.wait()
            self.removed.clear()
            if self.udid is None:
                # Not matched in this session, so nothing is settled and pairing is on offer.
                continue
            relay.refused.clear()
            relay.recognised.clear()
            await self.advert.renew(relay)
            try:
                await asyncio.wait_for(relay.refused.wait(), patience)
            except asyncio.TimeoutError:
                continue
            try:
                await asyncio.wait_for(relay.recognised.wait(), patience)
            except asyncio.TimeoutError:
                raise RecordStale("The device no longer has a pairing with this Mac.")

    async def recognising(self, patience=5):
        """Stops this relay when Apple's daemon does not know the device by the record saved for
        it, which happens when the device was paired again since. Xcode's list still has the
        device as paired then, and Xcode would never come to the relay. It has to refuse two
        adverts, each with no match after it: a daemon that says nothing is not evidence."""
        relay = self.relay
        for again in (True, False):
            await relay.refused.wait()
            try:
                await asyncio.wait_for(relay.recognised.wait(), patience)
            except asyncio.TimeoutError:
                pass
            else:
                # Known. The relay runs until one of its jobs ends, so this one does not.
                await asyncio.Event().wait()
            if again:
                relay.refused.clear()
                await self.advert.renew(relay)
        raise RecordStale("Apple's daemon does not know the device by its saved record.")

    async def guard(self, lan):
        while True:
            await asyncio.sleep(3)
            if await home_network(lan) != (lan, self.relay.host):
                raise Moved
            if self.advert.proc and self.advert.proc.returncode is not None and not self.advert.lock.locked():
                raise RuntimeError("Bonjour publication stopped.")
            self.check()

    def check(self):
        """Raise what ended one of this VPN session's jobs. For a device that was found over
        its VPN, anything; for one Xcode knew, only that Xcode has forgotten it."""
        for task in self.session:
            if task.done() and not task.cancelled() and (
                    self.bootstrap or isinstance(task.exception(), NotPaired)):
                task.result()


async def front(args, records=None, commands=None, viewer=None):
    if records is None:
        saved = profile_path(args.udid)
        if not saved.exists():
            raise ValueError("Run capture on shared Wi-Fi first.")
        # The device may be away when this starts, and CoreDevice is slow to say so. Every live
        # read checks that the device is still the one that was captured.
        profile = json.loads(saved.read_text())
        if profile["udid"] != args.udid:
            raise ValueError("CoreDevice identity changed. Capture again.")
        device = profile["device"]
    else:
        if args.udid is not None or commands is None or not re.fullmatch("[a-f0-9]{64}", viewer or ""):
            raise ValueError("Device discovery requires the bound VPN session and Mirror viewer.")
        profile, device = records.record, None
    validate(profile)
    # A Mac moves between Ethernet and Wi-Fi, and is at times on neither. The relay waits for
    # a network and starts again on the next one: it does not stop for the want of one.
    found = await home_network(args.lan)
    if not found:
        event("front", state="no-network")
        while not found:
            await asyncio.sleep(3)
            found = await home_network(args.lan)
    lan, host = found
    if records is not None:
        profile, revision = records.record, records.revision
        records.changed.clear()
    else:
        revision = 0
    version = validate(profile)
    home = LanRoute()
    relay = Relay(host, home, profile["instance"] if records is not None else None)
    if records is not None:
        relay.identified = records.identified
    relay.home = home
    relay.ports = [profile["port"]]
    async with AsyncExitStack() as stack:
        stack.push_async_callback(relay.close)
        # Keep the control listener below the dynamic range used by Apple tunnels.
        relay.control = await relay.listen(args.port, profile["port"], "control")
        predicate = LOG_FILTER + " AND (" + TUNNEL_LOG + UNRESOLVED_LOG + ' OR eventMessage CONTAINS "' + RECORD_REMOVED + '")'
        logs = await stack.enter_async_context(child(
            "/usr/bin/log", "stream", "--style", "ndjson", "--predicate", predicate))
        advert = Advert(profile, host, relay.control)
        stack.push_async_callback(advert.withdraw)
        state = Front(args.udid, device, version, relay, advert,
                      profile if records is not None else None, viewer, records, revision)
        muted.add("handshake")
        tasks = []
        try:
            if records is None:
                await state.use(home)
            else:
                route = await commands.get()
                if not route.startswith("vpn "):
                    raise ValueError("Device discovery has no active VPN route.")
                await state.use(AgentSocket(AGENT_V4, Path(route[4:])))
            await advert.publish()
            event("front", state="advertising", interface="lo0", address=host, port=relay.control, network=lan)
            tasks = [asyncio.create_task(job) for job in (
                state.watching(logs), state.commands(commands), state.beckon(), state.move(),
                state.guard(lan), meter(relay))]
            if records is not None:
                tasks.append(asyncio.create_task(state.updating()))
                tasks.append(asyncio.create_task(state.losing()))
            else:
                tasks.append(asyncio.create_task(state.parting()))
                if args.rediscover:
                    tasks.append(asyncio.create_task(state.recognising()))
            done, _ = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
            for task in done:
                task.result()
        except Moved:
            event("front", state="network-changed")
        finally:
            for task in tasks + state.session:
                task.cancel()
            await asyncio.gather(*tasks, *state.session, return_exceptions=True)


async def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("capture", help="Save a verified Bonjour record on shared Wi-Fi").add_argument("udid")
    check = commands.add_parser("probe", help="Read the RemotePairing version through a loopback relay")
    check.add_argument("peer", type=bridge_peer)
    check.add_argument("--port", type=int, default=49152)
    run = commands.add_parser("serve", help="Publish the record on a trusted LAN until Ctrl-C")
    run.add_argument("udid")
    run.add_argument("peer", type=bridge_peer)
    run.add_argument("--lan", required=True, help="Trusted Mac LAN interface, for example en0")
    run.add_argument("--record", type=Path, help="One remote Bonjour record, checked live by Apple")
    startup = run.add_mutually_exclusive_group()
    startup.add_argument("--hold-first-open", action="store_true",
                         help="Reserve the first TCP open for Apple with a matching standalone agent host")
    startup.add_argument("--wait-for-wifi", action="store_true",
                     help="Wait up to three minutes for the phone's pairing service to open")
    stay = commands.add_parser("front", help="Stay in front of the device for Xcode; the route is read from standard input")
    stay.add_argument("udid")
    stay.add_argument("--lan", help="Mac LAN interface, for example en0. Without it, the one this Mac reaches "
                                    "the internet through, followed as that changes")
    stay.add_argument("--port", type=int, default=49151,
                      help="Where Xcode finds the relay; one for each device in front of which a relay stays")
    stay.add_argument("--rediscover", action="store_true",
                      help=f"Exit with {RECORD_STALE} when the saved record no longer leads to the device, "
                           "for a device that can be found over its VPN instead")
    for command in (check, run):
        command.add_argument("--agent-socket", type=Path,
                             help=f"Local VPN agent socket for peer {AGENT_V4} or {AGENT_V6}")
    args = parser.parse_args()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        loop.add_signal_handler(sig, asyncio.current_task().cancel)
    if args.command == "capture":
        await capture(args.udid)
        return
    if args.command == "front":
        if args.lan is not None and not re.fullmatch(r"en\d+", args.lan):
            parser.error("Use the name of an Ethernet or Wi-Fi interface.")
        if not 49100 <= args.port <= 49151:
            parser.error("Keep the relay's port just below the range Apple's tunnels use.")
        await front(args)
        return
    if args.agent_socket:
        route = AgentSocket(args.peer, args.agent_socket)
    elif args.peer == AGENT_V6:
        parser.error("The AXe IPv6 route requires --agent-socket.")
    else:
        interface = await vpn_interface(args.peer) if args.command == "serve" else None
        route = NetworkRoute(args.peer, interface)
    if args.command == "probe":
        if not 49152 <= args.port <= 65535:
            parser.error("Use the high TCP port advertised by the paired device.")
        await probe(route, args.port, 26)
    else:
        if args.hold_first_open and (not args.agent_socket or args.record):
            parser.error("Holding the first open requires an AXe agent socket and local capture.")
        if not re.fullmatch(r"en\d+", args.lan):
            parser.error("Use the name of an Ethernet or Wi-Fi interface.")
        await serve(args, route)


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except asyncio.CancelledError:
        event("stopped")
    except NotPaired:
        # Said by whoever runs this, which stops for it too.
        sys.exit(NOT_PAIRED)
    except RecordStale as error:
        event("record-stale", reason=str(error))
        sys.exit(RECORD_STALE)
    except (ValueError, KeyError, OSError, RuntimeError, asyncio.TimeoutError) as error:
        event("error", reason=str(error) or "operation timed out")
        sys.exit(1)
