"""Read a paired device's public Bonjour record and check CoreDevice's live state."""

import asyncio
import base64
import ipaddress
import json
import os
import re
import shlex
import tempfile
from contextlib import asynccontextmanager
from pathlib import Path
from uuid import UUID

SERVICE = "_remotepairing._tcp"
DNS = "/usr/bin/dns-sd"
CTL = ("/usr/bin/xcrun", "devicectl", "device")
LOG_FILTER = 'process == "remotepairingd" AND subsystem == "com.apple.dt.remotepairing"'


def home():
    """Where AXe keeps its files. AXE_REMOTE_HOME names another folder, as it does for axe."""
    given = os.environ.get("AXE_REMOTE_HOME", "")
    return Path(given) if given.startswith("/") else Path.home() / "Library/Application Support/AXe"


def event(name, /, **fields):
    # The event's name is taken by position only: a field may itself be called "name".
    print(json.dumps(dict(event=name, **fields)), flush=True)


@asynccontextmanager
async def child(*args, stdout=asyncio.subprocess.PIPE, stdin=asyncio.subprocess.DEVNULL):
    proc = await asyncio.create_subprocess_exec(
        *args, stdin=stdin, stdout=stdout,
        stderr=asyncio.subprocess.DEVNULL, start_new_session=True)
    try:
        yield proc
    finally:
        if proc.returncode is None:
            try:
                proc.terminate()
                await asyncio.wait_for(proc.wait(), 2)
            except asyncio.TimeoutError:
                proc.kill()
                await proc.wait()
            except ProcessLookupError:
                await proc.wait()


async def output(*args, timeout=15):
    async with child(*args) as proc:
        data, _ = await asyncio.wait_for(proc.communicate(), timeout)
        if proc.returncode:
            raise RuntimeError(f"{Path(args[0]).name} {args[1]} exited {proc.returncode}")
        return data.decode()


async def info(udid, operation="details"):
    raw = await output(*CTL, "info", operation, "--device", udid, "-q", "-t", "10", "-j", "-")
    return json.loads(raw)["result"]


# What the bridge and its relay exit with when Xcode has forgotten the device they were started for.
NOT_PAIRED = 3


class NotPaired(ValueError):
    """Xcode on this Mac does not have the device as paired: it never met it, or has since
    forgotten it."""


# What they exit with when the record saved for the device no longer leads to it.
RECORD_STALE = 4


class RecordStale(RuntimeError):
    """What was saved about the device is no longer it, though Xcode may still list it as paired:
    it was paired again since, or this Mac was removed on the device."""


async def paired(udid):
    record = await info(udid)
    props = record["properties"]
    conn = props["connection"]
    if (props["hardware"].get("udid") != udid or props["hardware"]["reality"] != "physical"
            or conn.get("pairingState") != "paired"):
        raise NotPaired("Select an already paired physical device by hardware UDID.")
    return record["identifier"], conn


def log_message(line):
    if not line.startswith(b"{"):
        return ""
    row = json.loads(line)
    image = row.get("processImagePath") or ""
    if image.startswith(("/System/", "/Library/Apple/")) and image.endswith("/remotepairingd"):
        return row.get("eventMessage", "")
    return ""


async def browse():
    async with child(DNS, "-Z", SERVICE, "local.") as proc:
        try:
            await asyncio.wait_for(proc.wait(), 4)
            raise RuntimeError("Bonjour browse stopped early.")
        except asyncio.TimeoutError:
            proc.terminate()
            raw, _ = await proc.communicate()
    ports, texts = {}, {}
    for line in raw.decode().splitlines():
        fields = line.split(None, 2)
        if len(fields) != 3 or not fields[0].endswith("." + SERVICE):
            continue
        key = fields[0].split(".")[0]
        if fields[1] == "SRV":
            ports[key] = int(fields[2].split()[2])
        elif fields[1] == "TXT":
            texts[key] = shlex.split(fields[2])
    return {key: (ports[key], texts[key]) for key in ports.keys() & texts.keys()}


def validate(profile):
    ident, port, txt = profile["instance"], profile["port"], profile["txt"]
    if str(UUID(ident)).upper() != ident or not 49152 <= port <= 65535:
        raise ValueError("Unexpected RemotePairing service name or port.")
    if not all(re.fullmatch(r"[A-Za-z0-9]+=[A-Za-z0-9+/=._-]*", field) for field in txt):
        raise ValueError("Unexpected Bonjour TXT format.")
    fields = dict(field.split("=", 1) for field in txt)
    if fields["identifier"] != ident or not fields["authTag"] or not fields["ver"].isdigit():
        raise ValueError("Incomplete RemotePairing advertisement.")
    return int(fields["ver"])


def remote_record(file):
    """Read a single device's public service fields. Never import pairing material."""
    values = {}
    for row in file.read_text().splitlines():
        if not row.strip():
            continue
        key, sep, value = row.strip().partition("=")
        if (not sep or key in values or not value or len(value) > 128
                or key not in {"port", "identifier", "authTag", "ver", "minVer", "flags"}):
            raise ValueError("Use one unique RemotePairing field per line.")
        values[key] = value
    port = int(values.pop("port"))
    profile = dict(instance=values["identifier"], port=port,
                   txt=[f"{key}={value}" for key, value in values.items()])
    validate(profile)
    return profile


def device_record(text):
    """A fresh public Bonjour record from the selected device's authenticated VPN."""
    if len(b"axe-device/1 ") + len(text.encode("utf-8")) > 512:
        raise ValueError("Device discovery record exceeds the datagram limit.")

    def unique(fields):
        result = {}
        for key, value in fields:
            if key in result:
                raise ValueError("Duplicate device discovery field.")
            result[key] = value
        return result

    record = json.loads(text, object_pairs_hook=unique)
    if (not isinstance(record, dict) or set(record) != {"name", "port", "txt"}
            or not isinstance(record["name"], str) or type(record["port"]) is not int
            or not isinstance(record["txt"], str)):
        raise ValueError("Invalid device discovery fields.")
    raw = base64.b64decode(record["txt"], validate=True)
    if not 1 <= len(raw) <= 384 or base64.b64encode(raw).decode("ascii") != record["txt"]:
        raise ValueError("Invalid device discovery TXT encoding.")
    fields, offset, keys = [], 0, set()
    while offset < len(raw):
        length = raw[offset]
        offset += 1
        if not length or offset + length > len(raw):
            raise ValueError("Incomplete device discovery TXT record.")
        field = raw[offset:offset + length].decode("ascii")
        offset += length
        key = field.partition("=")[0].lower()
        if key in keys:
            raise ValueError("Duplicate device discovery TXT field.")
        keys.add(key)
        fields.append(field)
    # dns-sd takes one argument per TXT string. Keep their bytes and order unchanged.
    encoded = b"".join(bytes([len(field.encode("ascii"))]) + field.encode("ascii") for field in fields)
    if encoded != raw:
        raise ValueError("Device discovery TXT did not round-trip.")
    profile = dict(instance=record["name"], port=record["port"], txt=fields, txtData=record["txt"])
    validate(profile)
    return profile


def resolved_device(message, instance):
    prefix = f"Resolved bonjour advert {instance} to identity associated with udid "
    return message[len(prefix):] if message.startswith(prefix) else None


def unresolved(message, instance):
    """Apple's daemon matched this advert to no device it trusts. Two daemons run on a Mac and one
    of them says this of every device, so by itself it is not evidence: no match has to follow."""
    return message == f"Resolved bonjour advert {instance} to identity nil, udid nil"


def resolved_instance(message, udid):
    """The advert Apple's daemon has just matched to this device, when the line says so."""
    match = re.fullmatch(r"Resolved bonjour advert ([0-9A-F-]{36}) to identity associated with udid "
                         + re.escape(udid), message)
    return match[1] if match else None


async def lookup(instance):
    """The port and host a live RemotePairing advert names, or None once the advert has gone."""
    async def first(lines):
        async for line in lines:
            match = re.search(rb" can be reached at (\S+?):(\d+) ", line)
            if match and 49152 <= int(match[2]) <= 65535:
                return int(match[2]), match[1].decode()
        return None

    async with child(DNS, "-L", instance, SERVICE, "local.") as proc:
        try:
            return await asyncio.wait_for(first(proc.stdout), 3)
        except asyncio.TimeoutError:
            return None


async def address(host):
    """The private IPv4 address a Bonjour host name has on this network, or None."""
    async def first(lines):
        async for line in lines:
            match = re.search(rb"\s(\d+\.\d+\.\d+\.\d+)\s+\d+\s*$", line)
            if match:
                try:
                    return private_ip(match[1].decode())
                except ValueError:
                    pass
        return None

    async with child(DNS, "-G", "v4", host) as proc:
        try:
            return await asyncio.wait_for(first(proc.stdout), 3)
        except asyncio.TimeoutError:
            return None


async def inventory(udid):
    """How CoreDevice's own list has the paired device: its connection's state and transport."""
    # "device info details" tries the old Wi-Fi address during a handoff.
    # Read the local inventory until the device has left that network.
    listing = json.loads(await output("/usr/bin/xcrun", "devicectl", "list", "devices",
                                      "-q", "-t", "8", "-j", "-"))
    for item in listing["result"]["devices"]:
        props = item["properties"]
        hardware = props["hardware"]
        if hardware.get("udid") == udid and hardware.get("reality") == "physical":
            if props["connection"].get("pairingState") == "paired":
                return props["connection"]
    raise NotPaired("Select a paired physical device by hardware UDID.")


async def connection_state(udid):
    return (await inventory(udid))["state"]


async def look(udid):
    """One read of Xcode's list: how it has the device ({} when it does not, or could not be
    read), and whether it was read and does not have the device as paired. A list that could
    not be read says nothing either way."""
    try:
        return await inventory(udid), False
    except NotPaired:
        return {}, True
    except (RuntimeError, ValueError, KeyError, TypeError, asyncio.TimeoutError):
        return {}, False


async def forgotten(udid):
    """True only when Xcode's list was read and does not have the device as paired."""
    return (await look(udid))[1]


def profile_path(udid):
    if not re.fullmatch(r"[A-Fa-f0-9]{8}-[A-Fa-f0-9]{16}|[A-Fa-f0-9]{40}", udid):
        raise ValueError("Expected a physical hardware UDID.")
    return home() / "remote-device" / (udid + ".json")


def save(profile):
    target = profile_path(profile["udid"])
    target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", dir=target.parent, delete=False) as stream:
        json.dump(profile, stream)
    os.replace(stream.name, target)


async def capture(udid):
    device, _ = await paired(udid)
    records = await browse()
    if not records:
        raise RuntimeError("No RemotePairing records. Join the Mac's Wi-Fi and unlock the device.")
    predicate = LOG_FILTER + ' AND eventMessage CONTAINS "to identity associated with udid ' + udid + '"'
    logs = await output("/usr/bin/log", "show", "--last", "90m", "--style", "ndjson",
                        "--predicate", predicate, timeout=45)
    for line in reversed(logs.encode().splitlines()):
        message = log_message(line)
        for instance, (port, txt) in records.items():
            if resolved_device(message, instance) != udid:
                continue
            profile = dict(udid=udid, device=device, instance=instance, port=port, txt=txt)
            version = validate(profile)
            save(profile)
            event("captured", port=port, version=version)
            return
    raise RuntimeError("No live advert matched this UDID in Apple's log. Rejoin Wi-Fi and retry.")


def private_ip(value):
    addr = ipaddress.IPv4Address(value)
    if not any(addr in ipaddress.ip_network(net) for net in
               ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10")):
        raise ValueError("Use a private IPv4 or Tailscale address.")
    return str(addr)
