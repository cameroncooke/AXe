#!/usr/bin/env python3
"""Run Xcode tools on a trusted paired Mac over SSH. Build and sign on the agent Mac."""

import argparse
import re
import shlex
import subprocess
import sys
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("-F", metavar="CONFIG", help="OpenSSH configuration file")
    parser.add_argument("host", help="SSH host alias with a known host key")
    parser.add_argument("udid", help="Hardware UDID of the device at the station")
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("state", help="Read live passcode state")
    commands.add_parser("processes", help="List processes")
    for action in ("launch", "console"):
        cmd = commands.add_parser(action)
        cmd.add_argument("bundle_id")
        cmd.add_argument("--no-activate", action="store_true", help="Request a background launch")
        if action == "launch":
            cmd.add_argument("--start-stopped", action="store_true", help="Wait for a debugger")
    for action in ("stage", "install", "test", "debug"):
        cmd = commands.add_parser(action)
        cmd.add_argument("product", type=Path, help="Signed .app or, for test, .xctestproducts")
        if action == "debug":
            cmd.add_argument("pid", type=int, help="PID of your running development app")
    args = parser.parse_args()
    if not re.fullmatch(r"[a-zA-Z0-9_][a-zA-Z0-9_.@-]*", args.host):
        parser.error("Use an SSH host alias.")
    if not re.fullmatch(r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f]{40}", args.udid):
        parser.error("Use the device hardware UDID.")
    ssh = ["/usr/bin/ssh", "-o", "StrictHostKeyChecking=yes", "-o", "BatchMode=yes",
           "-o", "ForwardAgent=no", "-o", "ClearAllForwardings=yes", "-o", "ConnectTimeout=10"]
    if args.F:
        ssh.extend(["-F", args.F])

    def remote(command, interactive=False, **kwargs):
        if not interactive:
            kwargs.setdefault("stdin", subprocess.DEVNULL)
        return subprocess.run([*ssh, "-t" if interactive else "-T", args.host, command],
                              check=True, **kwargs)

    ctl = ["/usr/bin/xcrun", "devicectl", "device"]
    target = ["--device", args.udid]
    if args.action in ("state", "processes"):
        operation = "lockState" if args.action == "state" else "processes"
        remote(shlex.join(ctl + ["info", operation, *target, "-q", "-j", "-", "-t", "20"]))
        return
    if args.action in ("launch", "console"):
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.-]+", args.bundle_id):
            parser.error("Expected an application bundle identifier.")
        flags = ["--console"] if args.action == "console" else ["-q", "-j", "-"]
        if args.no_activate:
            flags.append("--no-activate")
        if args.action == "launch" and args.start_stopped:
            flags.append("--start-stopped")
        remote(shlex.join(ctl + ["process", "launch", *target, *flags, args.bundle_id]))
        return

    product = args.product.resolve(strict=True)
    suffix = ".xctestproducts" if args.action == "test" else ".app"
    if product.suffix != suffix or not product.is_dir():
        parser.error(f"Expected a {suffix} directory.")
    if suffix == ".app":
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", product], check=True)
    if args.action == "debug" and args.pid <= 0:
        parser.error("Expected a positive process ID.")

    # Upload the product only. Retain the local name, including spaces, inside the archive.
    root = remote("mktemp -d /tmp/axe-products.XXXXXXXXXX", capture_output=True, text=True).stdout.strip()
    if not re.fullmatch(r"/tmp/axe-products\.[a-zA-Z0-9]{10}", root):
        raise RuntimeError("Station did not return a private staging path.")
    item = root + "/" + product.name
    try:
        with subprocess.Popen(["/usr/bin/tar", "-czf", "-", "-C", product.parent, "--", product.name],
                              stdout=subprocess.PIPE) as archive:
            with archive.stdout:
                remote(f"/usr/bin/tar -xzf - -C {root}", stdin=archive.stdout)
            if archive.wait():
                raise RuntimeError("Could not archive product.")
        if suffix == ".app":
            remote(shlex.join(["/usr/bin/codesign", "--verify", "--strict", item]))
        if args.action == "stage":
            print("Station verified the signed application.")
        elif args.action == "install":
            remote(shlex.join(ctl + ["install", "app", *target, item]))
        elif args.action == "test":
            remote(shlex.join(["/usr/bin/xcodebuild", "test-without-building", "-testProductsPath",
                               item, "-destination", "platform=iOS,id=" + args.udid]))
        elif args.action == "debug":
            remote(shlex.join(["/usr/bin/xcrun", "lldb", "--no-lldbinit", item,
                               "-o", "device select " + args.udid,
                               "-o", f"device process attach -p {args.pid}"]), interactive=True)
    finally:
        remote(f"/bin/rm -r -- {root}")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as exc:
        sys.exit(exc.returncode)
    except (OSError, RuntimeError) as exc:
        sys.exit(str(exc))
