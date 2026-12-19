"""Read a paired device's public Bonjour record and check CoreDevice's live state."""

import asyncio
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


def event(name, **fields):
    print(json.dumps(dict(event=name, **fields)), flush=True)


@asynccontextmanager
async def child(*args, stdout=asyncio.subprocess.PIPE):
    proc = await asyncio.create_subprocess_exec(
        *args, stdin=asyncio.subprocess.DEVNULL, stdout=stdout,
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


async def paired(udid):
    record = await info(udid)
    props = record["properties"]
    conn = props["connection"]
    if (props["hardware"].get("udid") != udid or props["hardware"]["reality"] != "physical"
            or conn.get("pairingState") != "paired"):
        raise ValueError("Select an already paired physical device by hardware UDID.")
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


def resolved_device(message, instance):
    prefix = f"Resolved bonjour advert {instance} to identity associated with udid "
    return message[len(prefix):] if message.startswith(prefix) else None


def profile_path(udid):
    if not re.fullmatch(r"[A-Fa-f0-9]{8}-[A-Fa-f0-9]{16}|[A-Fa-f0-9]{40}", udid):
        raise ValueError("Expected a physical hardware UDID.")
    return home() / "remote-device" / (udid + ".json")


async def capture(udid):
    target = profile_path(udid)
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
            target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            with tempfile.NamedTemporaryFile("w", dir=target.parent, delete=False) as stream:
                json.dump(profile, stream)
            os.replace(stream.name, target)
            event("captured", port=port, version=version)
            return
    raise RuntimeError("No live advert matched this UDID in Apple's log. Rejoin Wi-Fi and retry.")


def private_ip(value):
    addr = ipaddress.IPv4Address(value)
    if not any(addr in ipaddress.ip_network(net) for net in
               ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10")):
        raise ValueError("Use a private IPv4 or Tailscale address.")
    return str(addr)
