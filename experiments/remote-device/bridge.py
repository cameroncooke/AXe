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

from discovery import (CTL, DNS, LOG_FILTER, SERVICE, capture, child, event, info,
                       log_message, output, paired, private_ip, profile_path,
                       remote_record, resolved_device, validate)


AGENT_V4 = "10.78.69.2"
AGENT_V6 = "fd78:6178:6500::2"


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

    async def listen(self, local, remote, kind):
        def accept(reader, writer):
            task = asyncio.create_task(self.forward(reader, writer, remote, kind))
            self.connections.add(task)
            task.add_done_callback(self.connections.discard)

        server = await asyncio.start_server(accept, self.host, local, reuse_address=False)
        number = server.sockets[0].getsockname()[1]
        self.listeners[number] = server
        return number

    async def forward(self, reader, writer, remote, kind):
        client, source = writer.get_extra_info("peername")
        port = writer.get_extra_info("sockname")[1]
        upstream = None
        tasks = []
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
            if kind == "control" and self.opening is not None:
                device, upstream = self.opening
                self.opening = None
                if device.at_eof():
                    raise ConnectionError("The phone closed the reserved connection.")
            else:
                device, upstream = await asyncio.wait_for(self.route.connect(remote), 8)
            if kind != "probe":
                event("forwarding", channel=kind, port=remote)
            if kind == "tunnel":
                self.received[writer] = 0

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
            if upstream:
                upstream.close()
                self.received.pop(writer, None)
            writer.close()
            await asyncio.gather(*tasks, return_exceptions=True)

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


async def wait_for_wifi(route, port, version):
    # Start while CoreDevice still sees an offline phone. Publish as soon as the
    # advertised service accepts a real handshake, before the ordinary LAN path wins.
    event("waiting-for-wifi", port=port)
    deadline = time.monotonic() + 180
    while time.monotonic() < deadline:
        try:
            await probe(route, port, version)
            return
        except (ConnectionError, asyncio.TimeoutError):
            await asyncio.sleep(0.25 if isinstance(route, AgentSocket) else 1)
    raise RuntimeError("RemotePairing did not answer within three minutes.")


async def watch(proc, udid, relay):
    endpoint = re.compile(r"tunnel-\d+: Got tunnel endpoint: '" + re.escape(relay.host)
                          + r"(?:%\w+)?[.:](\d+)'")
    deadline = 0
    async for line in proc.stdout:
        msg = log_message(line)
        if relay.pending_instance:
            resolved = resolved_device(msg, relay.pending_instance)
            if resolved is not None:
                if resolved != udid:
                    raise ValueError("Apple matched the supplied record to a different device.")
                if not relay.identified.is_set():
                    event("identity-matched")
                    relay.identified.set()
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


async def monitor(udid, device, relay):
    await relay.control_ready.wait()
    started = time.monotonic()
    while True:
        ready = False
        try:
            current, conn = await paired(udid)
            if current != device or conn.get("transportType") == "wired":
                raise ValueError("CoreDevice changed identity or selected USB. Stopping.")
            if (conn.get("state") == "connected" and conn.get("transportType") == "localNetwork"
                    and conn.get("tunnelIPAddressString") and relay.received):
                before = relay.received.copy()
                lock = await info(udid, "lockState")
                if lock["deviceIdentifier"] != device:
                    raise ValueError("Unexpected device in live lock state.")
                for writer, count in before.items():
                    if relay.received.get(writer, 0) > count:
                        port = writer.get_extra_info("sockname")[1]
                        event("ready", port=port, received=relay.received[writer],
                              passcodeRequired=lock.get("passcodeRequired"),
                              unlockedSinceBoot=lock.get("unlockedSinceBoot"))
                        ready = True
                        break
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
        await wait_for_wifi(route, profile["port"], version)
    elif not early and not args.hold_first_open:
        await probe(route, profile["port"], version)
    if await lan_address(args.lan) != host:
        raise RuntimeError("The LAN address changed. Check the Mac's interfaces.")
    await route.check()
    relay = Relay(host, route, profile["instance"] if args.record else None)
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
        predicate = LOG_FILTER + (' AND (eventMessage CONTAINS "Sending tunnel establish request"'
                                  ' OR eventMessage CONTAINS "Got tunnel endpoint"'
                                  ' OR eventMessage CONTAINS "to identity associated with udid")')
        logs = await stack.enter_async_context(child(
            "/usr/bin/log", "stream", "--style", "ndjson", "--predicate", predicate))
        advert = await stack.enter_async_context(child(
            DNS, "-i", args.lan, "-P", profile["instance"], SERVICE, "local.",
            str(relay.control), "axe-" + uuid4().hex + ".local.", host, *profile["txt"],
            stdout=asyncio.subprocess.DEVNULL))
        event("advertising", interface=args.lan, vpn=route.name, port=relay.control)
        tasks = [asyncio.create_task(coro) for coro in (
            watch(logs, args.udid, relay), advert.wait(), hold(args.udid),
            monitor(args.udid, device, relay), guard_routes(relay, args.lan), meter(relay))]
        try:
            if early:
                await wait_for_wifi(route, profile["port"], version)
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
    except (ValueError, KeyError, OSError, RuntimeError, asyncio.TimeoutError) as error:
        event("error", reason=str(error) or "operation timed out")
        sys.exit(1)
