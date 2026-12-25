#!/usr/bin/env python3
"""End-to-end check of installing builds from the AXe Mirror app: groups, the fetch and storage.

One simulator runs the real AXe Mirror app, which AXe drives, against an `axe remote` host with a
store of made-up builds. A simulator installs nothing, so every install ends where iOS is handed
the build: by then it has been fetched whole and its digest has matched.

What it proves, in order:
  1. `axe remote builds --group` puts builds in named groups; the app lists an app's builds under
     them, newest group first, three builds to a group with a row that opens the rest, and can
     order the groups by name; an app with no group has its one flat list
  2. a download over 250 MB is asked about first; a fetch shows how much has come, of how much,
     the share and the speed; Cancel stops it and removes what had arrived
  3. a fetch started straight after Cancel starts; one the Mac cannot go on with says so and
     keeps what arrived
  4. that failure is said on the list of apps with the build's name, and not on another app's
     list or another build's screen
  5. Try Again carries on from what had arrived, without asking again
  6. a fetch cut short by the app closing is carried on by the next Install, and what is left of
     builds the Mac no longer offers is removed on connecting
  7. a build there is no room for is refused before anything is fetched, and one that would
     leave under 1 GB free is asked about first

It uses its own host key, viewer list and builds folder in a temporary folder and makes one
simulator of its own, which it deletes when it ends. It needs the internet: pairing goes through
a relay. It writes about 800 MB of made-up builds and removes them.

Usage: scripts/e2e-mirror-builds.py     (not part of `make e2e`; run it by hand, about ten minutes)

Environment (all optional):
  AXE_BIN_PATH                     the axe to test (default: the SwiftPM debug build, built first)
  AXE_MIRROR_E2E_VIEWER_APP        a built "AXe Mirror.app" for the simulator, signed to run locally
                                   (default: built here). Not one built with CODE_SIGNING_ALLOWED=NO:
                                   that app cannot read its Keychain, so it comes back from a
                                   relaunch as a device that was never paired, and step 6 fails
  AXE_MIRROR_E2E_KEEP              set to 1 to keep the temporary folder with the logs and pictures
"""
import base64
import hashlib
import importlib.util
import json
import os
import re
import shutil
import socket
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
spec = importlib.util.spec_from_file_location("e2e_mirror", os.path.join(ROOT, "scripts", "e2e-mirror.py"))
e2e = importlib.util.module_from_spec(spec)
spec.loader.exec_module(e2e)
run, check, failed, wait_for, events, event, text_of = e2e.run, e2e.check, e2e.failed, e2e.wait_for, e2e.events, e2e.event, e2e.text_of

WORK = tempfile.mkdtemp(prefix="axe-mirror-builds-e2e.")
AXE = os.environ.get("AXE_BIN_PATH")
APP = os.environ.get("AXE_MIRROR_E2E_VIEWER_APP")
SIM_NAME = "AXe E2E Mirror Builds Viewer"
BUNDLE = e2e.VIEWER_BUNDLE
MB = 1_000_000
BIG_SIZE = 800 * MB


def build_viewer():
    """The AXe Mirror app for the simulator, signed to run locally so that it has its Keychain."""
    project = os.path.join(ROOT, "AXeMirror")
    run(["xcodegen", "generate", "--spec", os.path.join(project, "project.yml")])
    derived = os.path.join(WORK, "AXeMirror-build")
    run(["xcodebuild", "-project", os.path.join(project, "AXeMirror.xcodeproj"), "-scheme", "AXeMirror", "-configuration", "Debug",
         "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", derived, "build"], timeout=1800)
    return os.path.join(derived, "Build/Products/Debug-iphonesimulator", "AXe Mirror.app")


def shot(udid, name):
    run(["xcrun", "simctl", "io", udid, "screenshot", os.path.join(WORK, name + ".png")], check=False)


def all_nodes(tree):
    stack = [tree]
    while stack:
        node = stack.pop()
        if isinstance(node, list):
            stack.extend(node)
        elif isinstance(node, dict):
            yield node
            stack.extend(node.get("children") or [])


def listening(udid):
    """The ports the AXe Mirror app on this simulator listens on: its server for builds, HTTPS and plain."""
    listed = run(["xcrun", "simctl", "spawn", udid, "launchctl", "list"]).stdout
    pid = next(line.split()[0] for line in listed.splitlines() if BUNDLE in line and line.split()[0].isdigit())
    found = run(["lsof", "-nP", "-a", "-p", pid, "-iTCP", "-sTCP:LISTEN"], check=False).stdout
    return sorted({int(match) for match in re.findall(r":(\d+) \(LISTEN\)", found)})


def texts(node):
    return " | ".join(filter(None, ((n.get("AXLabel") or "") + (" = " + str(n["AXValue"]) if n.get("AXValue") else "") for n in all_nodes(node))))


def tap_node(viewer, node):
    frame = node["frame"]
    viewer.axe_run("tap", "-x", str(float(frame["x"]) + float(frame["width"]) / 2), "-y", str(float(frame["y"]) + float(frame["height"]) / 2))


def alert_button(viewer, label):
    """A button of the alert on screen: the one with this label that is not the build's own."""
    hits = [n for n in all_nodes(viewer.tree()) if (n.get("AXLabel") or "") == label and n.get("AXUniqueId") != "builds.detail.install"
            and "Button" in (n.get("type") or n.get("role") or "Button")]
    return hits[0] if hits else None


def publish(builds_dir, bundle, ident, name, version, number, package_path, size, digest, order, notes, extra=None):
    folder = os.path.join(builds_dir, bundle, ident)
    os.makedirs(folder)
    os.link(package_path, os.path.join(folder, "app.ipa"))
    fields = {"schema_version": 1, "build_id": ident, "bundle_id": bundle, "name": name, "version": version, "build_number": number,
              "minimum_os": "17.5", "expires_at": "2099-01-01T00:00:00Z", "device_count": 1, "sha256": digest,
              "published_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 3600 + order * 60)), "size_bytes": size, "notes": notes}
    fields.update(extra or {})
    with open(os.path.join(folder, "metadata.json"), "w") as handle:
        json.dump(fields, handle)
    return os.path.join(folder, "app.ipa")


def to_hub(viewer):
    for _ in range(7):
        if viewer.find(identifier="hub.simulators") is not None:
            return
        e2e.go_back(viewer)
    raise RuntimeError("the Mac's menu was not reached")


def open_app(viewer, bundle):
    """From the Mac's menu: the app's row, which opens its builds, or its only build."""
    to_hub(viewer)
    if viewer.find(identifier="builds.app." + bundle) is None and viewer.find(identifier="builds.app.com.example.held") is None:
        viewer.tap_id("hub.builds")
        time.sleep(0.8)
    node = viewer.scroll_to("builds.app." + bundle)
    if node is None:
        raise RuntimeError(f"no row for {bundle}")
    viewer.tap_id("builds.app." + bundle)
    time.sleep(1.0)


def main():
    global AXE, APP
    print(f"Working folder: {WORK}", flush=True)
    if not AXE:
        run(["swift", "build"], cwd=ROOT, timeout=3600)
        AXE = os.path.join(run(["swift", "build", "--show-bin-path"], cwd=ROOT).stdout.strip(), "axe")
    APP = APP or build_viewer()
    listed = json.loads(run(["xcrun", "simctl", "list", "devices", "-j"]).stdout)["devices"]
    for devices in listed.values():
        for device in devices:
            if device["name"] == SIM_NAME:
                e2e.delete(device["udid"])
    device_type, runtime = e2e.newest_iphone()
    udid = run(["xcrun", "simctl", "create", SIM_NAME, device_type, runtime]).stdout.strip()
    hosting = None
    try:
        e2e.boot(udid)
        viewer = e2e.Simulator(AXE, udid)
        run(["xcrun", "simctl", "install", udid, APP])
        run(["xcrun", "simctl", "launch", "--terminate-running-process", udid, BUNDLE])
        key, viewers = os.path.join(WORK, "host.key"), os.path.join(WORK, "viewers.json")
        identity = ["--key-file", key, "--viewers-file", viewers]
        pair_log = os.path.join(WORK, "pair.log")
        pairing = e2e.start([AXE, "remote", "pair", "--json", "--name", e2e.MAC_NAME, *identity], pair_log, os.path.join(WORK, "pair.err"))
        code = wait_for("the pairing code", lambda: event(pair_log, "code"), 40)["code"]
        viewer.tap_id("home.pair")
        viewer.type_the_code()
        viewer.tap_id("pair.code")
        viewer.axe_run("type", code)
        viewer.tap_id("pair.submit")
        wait_for("the viewer to pair", lambda: event(pair_log, "paired"), 40)
        pairing.wait(timeout=15)
        viewer.tap_label("Done")
        wait_for("the list of Macs", lambda: (viewer.find(label="Your paired Macs") or viewer.find(label="Your Macs")), 15)

        # The store: one app with builds in two groups and in none, one with two builds in no
        # group, one large build, and one that says it takes more than any device has.
        builds_dir = os.path.join(WORK, "builds")
        os.makedirs(builds_dir)
        small_path = os.path.join(WORK, "small.ipa")
        small = os.urandom(700_000)
        with open(small_path, "wb") as handle:
            handle.write(small)
        small_digest = hashlib.sha256(small).hexdigest()
        big_path = os.path.join(WORK, "big.ipa")
        hasher = hashlib.sha256()
        with open(big_path, "wb") as handle:
            block = os.urandom(8 * MB)
            for index in range(BIG_SIZE // len(block)):
                piece = index.to_bytes(8, "big") + block[8:]
                handle.write(piece)
                hasher.update(piece)
        big_digest = hasher.hexdigest()
        h = {n: (str(n) * 32)[:32] for n in range(1, 8)}
        for n in range(1, 8):
            publish(builds_dir, "com.example.held", h[n], "Held App", "2.0", str(n), small_path, len(small), small_digest, n - 8, f"Held build {n}.")
        o1, o2 = "a" * 32, "b" * 32
        publish(builds_dir, "com.example.other", o1, "Other App", "1.0", "1", small_path, len(small), small_digest, 5, "Another app.")
        publish(builds_dir, "com.example.other", o2, "Other App", "1.0", "2", small_path, len(small), small_digest, 6, "Another app again.")
        big, big2 = "c" * 32, "d" * 32
        big_file = publish(builds_dir, "com.example.big", big, "Big App", "1.0", "1", big_path, BIG_SIZE, big_digest, 7, "A large build.",
                           {"installed_size_bytes": 900 * MB})
        huge = "e" * 32
        publish(builds_dir, "com.example.huge", huge, "Huge App", "1.0", "1", small_path, len(small), small_digest, 8, "Takes more than there is.",
                {"installed_size_bytes": 10 ** 14})
        # Groups are given with the command an agent would use.
        store = ["--builds", builds_dir]
        run([AXE, "remote", "builds", *store, "--group", h[2][:8], "Downloads", "Resumable downloads, with cancel."])
        run([AXE, "remote", "builds", *store, "--group", h[3][:8], "Analytics"])
        for n in (5, 6, 7):
            run([AXE, "remote", "builds", *store, "--group", h[n][:8], "Downloads"])
        said = run([AXE, "remote", "builds", *store, "--group", h[4][:8], "Downloads"]).stdout
        listing = json.loads(run([AXE, "remote", "builds", *store, "--json"]).stdout)["builds"]
        by_id = {b["build_id"]: b for b in listing}
        check("axe remote builds --group puts builds in named groups, and --json says so",
              by_id[h[4]].get("group") == "Downloads" and by_id[h[2]].get("group_description") == "Resumable downloads, with cancel."
              and by_id[h[3]].get("group") == "Analytics" and "group" not in by_id[h[1]] and "in the group Downloads" in said, said.strip())
        plain = run([AXE, "remote", "builds", *store]).stdout
        check("the plain list names each build's group", "Held App 2.0 (4) [Downloads]" in plain and "Held App 2.0 (3) [Analytics]" in plain and "Held App 2.0 (1)\t" in plain)
        refused = run([AXE, "remote", "publish", small_path, *store, "--group-description", "No group"], check=False)
        check("a description with no group is refused", refused.returncode != 0 and "--group" in refused.stderr, refused.stderr.strip()[-120:])

        host_log, host_err = os.path.join(WORK, "host.log"), os.path.join(WORK, "host.err")
        install_identity = os.path.join(WORK, "install-identity")
        hosting = e2e.start([AXE, "remote", "--builds", builds_dir, "--install-identity", install_identity, *identity], host_log, host_err)
        wait_for("the host to be ready", lambda: event(host_log, "ready"), 60)
        viewer.tap_id("home.connect")
        wait_for("the Mac's menu", lambda: viewer.find(identifier="hub.builds"), 40)
        time.sleep(1.5)
        container = run(["xcrun", "simctl", "get_app_container", udid, BUNDLE, "data"]).stdout.strip()
        caches = os.path.join(container, "Library", "Caches")

        def part(ident):
            try:
                return os.path.getsize(os.path.join(caches, f"build-{ident}.ipa"))
            except OSError:
                return None

        def sending(name):
            return text_of(host_err).count(f"sending {name}")

        # 1. Groups in an app's builds.
        try:
            open_app(viewer, "com.example.held")
            wait_for("the app's builds", lambda: viewer.find(identifier="builds.row." + h[7]), 20)
            time.sleep(0.8)
            shot(udid, "01-groups")
            tree = viewer.tree()
            ids = {n.get("AXUniqueId"): n for n in all_nodes(tree) if n.get("AXUniqueId")}
            y = lambda key: float(ids[key]["frame"]["y"]) if key in ids else None
            order = [y("builds.group.Downloads"), y("builds.row." + h[7]), y("builds.row." + h[6]), y("builds.row." + h[5]), y("builds.group.more.Downloads"),
                     y("builds.group.Analytics"), y("builds.row." + h[3]), y("builds.group."), y("builds.row." + h[1])]
            downloads = (ids.get("builds.group.Downloads") or {}).get("AXLabel") or ""
            other_label = (ids.get("builds.group.") or {}).get("AXLabel") or ""
            check("an app's builds are listed under their groups, the groups by their newest build, each group's newest first",
                  None not in order and order == sorted(order), str(order))
            check("a group says its name, what it is about and how many builds it has",
                  "Downloads" in downloads and "Resumable downloads, with cancel." in downloads and "5 builds" in downloads, downloads)
            check("the builds in no group come under a name of their own", "Other builds" in other_label and "1 build" in other_label, other_label)
            more = (ids.get("builds.group.more.Downloads") or {}).get("AXLabel") or ""
            check("a group lists its newest three builds, and a row says how many there are in all",
                  "builds.row." + h[4] not in ids and "builds.row." + h[2] not in ids and "All 5 builds" in more
                  and "builds.group.more.Analytics" not in ids and "builds.group.more." not in ids, more)
            # The menu over the groups orders them by name, with the builds in no group last, and back.
            viewer.tap_id("builds.groups.order")
            viewer.tap_label("By Name")
            time.sleep(1.0)
            shot(udid, "01a-by-name")
            ids = {n.get("AXUniqueId"): n for n in all_nodes(viewer.tree()) if n.get("AXUniqueId")}
            by_name = [y("builds.group.Analytics"), y("builds.group.Downloads"), y("builds.group.")]
            viewer.tap_id("builds.groups.order")
            viewer.tap_label("Latest Build First")
            time.sleep(1.0)
            ids = {n.get("AXUniqueId"): n for n in all_nodes(viewer.tree()) if n.get("AXUniqueId")}
            by_latest = [y("builds.group.Downloads"), y("builds.group.Analytics"), y("builds.group.")]
            check("the menu over the groups orders them by name, and by their latest build again",
                  None not in by_name + by_latest and by_name == sorted(by_name) and by_latest == sorted(by_latest), f"{by_name}, {by_latest}")
            viewer.tap_id("builds.group.more.Downloads")
            wait_for("the group's own screen", lambda: viewer.find(identifier="builds.row." + h[2]), 15)
            time.sleep(0.8)
            shot(udid, "01b-group-screen")
            ids = {n.get("AXUniqueId"): n for n in all_nodes(viewer.tree()) if n.get("AXUniqueId")}
            rows = [float(ids["builds.row." + h[n]]["frame"]["y"]) if "builds.row." + h[n] in ids else None for n in (7, 6, 5, 4, 2)]
            check("that row opens all of the group's builds on a screen of their own, under the group's name",
                  None not in rows and rows == sorted(rows) and "builds.group.Downloads" in ids and "builds.group.Analytics" not in ids
                  and "builds.row." + h[3] not in ids and "builds.row." + h[1] not in ids and "builds.group.more.Downloads" not in ids, str(rows))
            viewer.tap_id("builds.row." + h[4])
            wait_for("the build's own screen", lambda: viewer.find(identifier="builds.detail.install"), 15)
            time.sleep(0.8)
            shot(udid, "02-grouped-build")
            named = viewer.find(identifier="builds.detail.group") or {}
            check("a build's own screen says which group it is in", "Downloads" in (named.get("AXLabel") or ""), named.get("AXLabel") or "")
            # The first Install sets the device up: the certificate is trusted with simctl.
            viewer.tap_id("builds.detail.install")
            wait_for("the setup to open", lambda: viewer.find(identifier="local.setup.check"), 20)
            wait_for("the host's certificate", lambda: os.path.exists(os.path.join(install_identity, "identity.json")), 30)
            with open(os.path.join(install_identity, "identity.json")) as handle:
                authority = base64.b64decode(json.load(handle)["authority"])
            certificate = os.path.join(WORK, "authority.cer")
            with open(certificate, "wb") as handle:
                handle.write(authority)
            run(["xcrun", "simctl", "keychain", udid, "add-root-cert", certificate])
            viewer.tap_id("local.setup.check")
            wait_for("the app to find its own server trusted", lambda: viewer.find(identifier="local.setup.ready"), 30)
            seen = len(events(host_log))
            viewer.tap_id("local.setup.done")
            asked = wait_for("the small build to be handed to iOS", lambda: event(host_log, "installRequested", after=seen), 40)
            check("a small build installs with nothing asked", asked.get("build") == "4" and viewer.find(label="This is a large download") is None)
            # A simulator has no installer, so nothing ever fetches the build from the app: the case
            # of a device whose iOS drops what it was offered, which used to say nothing at all.
            unfetched = wait_for("the app to say iOS never came for the build", lambda: viewer.find(identifier="builds.problem"), 25)
            time.sleep(0.6)
            shot(udid, "02-ios-never-came")
            said = texts(unfetched)
            check("a build iOS never fetches is said to be one, on that build's screen, with Try Again",
                  "iOS did not come for the build" in said and viewer.find(identifier="builds.problem.retry") is not None, said)
            seen = len(events(host_log))
            viewer.tap_id("builds.problem.retry")
            again = wait_for("the build to be handed to iOS again", lambda: event(host_log, "installRequested", after=seen), 40)
            check("Try Again offers the copy the device already holds to iOS again", again.get("build") == "4" and sending("Held App 2.0 (4)") == 1,
                  f"{sending('Held App 2.0 (4)')} fetches from the start")
            wait_for("the app to say so a second time", lambda: viewer.find(identifier="builds.problem"), 25)
            # A caller that connects to the app's server and goes away without asking for anything,
            # as iOS's installer does when it does not trust the certificate. The simulator shares
            # this Mac's loopback, so the check plays that caller itself.
            seen = len(events(host_log))
            viewer.tap_id("builds.problem.retry")
            wait_for("the build to be handed to iOS a third time", lambda: event(host_log, "installRequested", after=seen), 40)
            ports = listening(udid)
            for port in ports:
                with socket.create_connection(("127.0.0.1", port), timeout=5):
                    pass
            dropped = wait_for("the app to say iOS hung up", lambda: viewer.find(identifier="builds.problem"), 25)
            time.sleep(0.6)
            shot(udid, "02a-ios-hung-up")
            said = texts(dropped)
            check("a caller that connects for the build and hangs up is said to be one, with where the certificate is switched on",
                  "iOS would not take the build from this device" in said and "Certificate Trust Settings" in said and len(ports) == 2, f"{said}; ports {ports}")
            viewer.tap_id("builds.problem.dismiss")
            time.sleep(0.8)
            open_app(viewer, "com.example.other")
            wait_for("the other app's builds", lambda: viewer.find(identifier="builds.row." + o2), 20)
            time.sleep(0.8)
            shot(udid, "03-flat")
            flat_ids = [n.get("AXUniqueId") for n in all_nodes(viewer.tree()) if (n.get("AXUniqueId") or "").startswith("builds.group")]
            check("an app with no build in a group has the one flat list it always had",
                  not flat_ids and viewer.find(identifier="builds.row." + o1) is not None, str(flat_ids))
        except (TimeoutError, RuntimeError, KeyError) as error:
            shot(udid, "01-failed")
            failed("groups", str(error))

        # 2. A large build: asked about first; then its progress, and Cancel.
        try:
            open_app(viewer, "com.example.big")
            wait_for("the big build's screen", lambda: viewer.find(identifier="builds.detail.install"), 15)
            time.sleep(0.8)
            viewer.tap_id("builds.detail.install")
            question = wait_for("the question", lambda: viewer.find(label="This is a large download"), 10)
            time.sleep(0.6)
            shot(udid, "04-large-question")
            said = texts(viewer.tree())
            check("a download over 250 MB is asked about first, with its size and what it takes once installed",
                  f"Big App 1.0 (1) is {BIG_SIZE // MB} MB to download and takes 900 MB once installed" in said, question.get("AXLabel") or "")
            tap_node(viewer, alert_button(viewer, "Cancel"))
            time.sleep(2.0)
            check("Cancel at the question fetches nothing", viewer.find(identifier="builds.fetching") is None and sending("Big App") == 0 and part(big) is None)

            viewer.tap_id("builds.detail.install")
            wait_for("the question again", lambda: viewer.find(label="This is a large download"), 10)
            time.sleep(0.5)
            tap_node(viewer, alert_button(viewer, "Install"))
            wait_for("the fetch to start", lambda: viewer.find(identifier="builds.fetching.cancel"), 15)
            seen_texts = []
            for _ in range(12):
                node = viewer.find(identifier="builds.fetching")
                if node is None:
                    break
                seen_texts.append(texts(node))
                if "/s" in seen_texts[-1]:
                    break
                time.sleep(0.3)
            shot(udid, "05-progress")
            last = seen_texts[-1] if seen_texts else ""
            check("a fetch says how much has come, of how much, the share and the speed",
                  re.search(r"\d.* of %d MB" % (BIG_SIZE // MB), last) is not None and re.search(r"\d+% · [\d.,]+ [KMG]B/s", last) is not None, last)
            held_before = part(big)
            viewer.tap_id("builds.fetching.cancel")
            wait_for("Install to come back", lambda: viewer.find(identifier="builds.detail.install"), 10)
            time.sleep(1.0)
            shot(udid, "06-cancelled")
            check("Cancel stops the fetch, says nothing and removes what had arrived",
                  viewer.find(identifier="builds.fetching") is None and viewer.find(identifier="builds.problem") is None
                  and (held_before or 0) > 0 and part(big) is None, f"{held_before} bytes had arrived; now {part(big)}")

            # 3. Straight after Cancel the Mac may still be sending the last piece: Install again
            # must simply start. Then the Mac cannot read the build, part-way.
            viewer.tap_id("builds.detail.install")
            wait_for("the question a third time", lambda: viewer.find(label="This is a large download"), 10)
            time.sleep(0.5)
            tap_node(viewer, alert_button(viewer, "Install"))
            wait_for("the second fetch to start", lambda: viewer.find(identifier="builds.fetching.cancel"), 15)
            wait_for("some of it to arrive", lambda: (part(big) or 0) > BIG_SIZE // 10, 60, every=0.05)
            os.chmod(big_file, 0)
            problem = wait_for("the failure", lambda: viewer.find(identifier="builds.problem"), 30)
            kept = part(big)
            time.sleep(0.6)
            shot(udid, "07-failed-fetch")
            said = texts(problem)
            check("a fetch started straight after Cancel starts, and one the Mac cannot go on with says so and keeps what arrived",
                  "The Mac could not send the build" in said and "Try Again carries on from" in said and (kept or 0) > BIG_SIZE // 10
                  and (kept or 0) < BIG_SIZE, f"{said}; {kept} bytes kept")

            # 4. Where the failure is said.
            to_hub(viewer)
            time.sleep(0.8)
            shot(udid, "08-problem-on-menu")
            about = viewer.find(identifier="builds.problem.build") or {}
            check("on the list of apps the failure names its build", "Big App 1.0 (1)" in (about.get("AXLabel") or texts(viewer.find(identifier="builds.problem") or {})),
                  about.get("AXLabel") or "")
            open_app(viewer, "com.example.held")
            wait_for("the held app's builds", lambda: viewer.find(identifier="builds.row." + h[7]), 20)
            time.sleep(0.8)
            shot(udid, "09-other-app-list")
            on_list = viewer.find(identifier="builds.problem") is None
            viewer.tap_id("builds.row." + h[6])
            wait_for("another build's screen", lambda: viewer.find(identifier="builds.detail.install"), 15)
            time.sleep(0.8)
            shot(udid, "10-other-build")
            check("another app's list and another build's screen say nothing of it", on_list and viewer.find(identifier="builds.problem") is None)

            # 5. Try Again carries on from where it stopped.
            os.chmod(big_file, 0o644)
            to_hub(viewer)
            before_sending = sending("Big App 1.0")
            seen = len(events(host_log))
            node = viewer.scroll_to("builds.problem.retry") or viewer.find(identifier="builds.problem.retry")
            viewer.tap_id("builds.problem.retry")
            time.sleep(1.0)
            asked_again = viewer.find(label="This is a large download") is not None
            handed = wait_for("the big build to be handed to iOS", lambda: event(host_log, "installRequested", after=seen), 180)
            check("Try Again asks nothing again and carries on from what had arrived: the Mac is not asked for the start a second time, and the whole file's digest matches",
                  not asked_again and handed.get("bundleID") == "com.example.big" and sending("Big App 1.0") == before_sending and part(big) == BIG_SIZE,
                  f"{before_sending} starts from nothing before and {sending('Big App 1.0')} after; file {part(big)}")
        except (TimeoutError, RuntimeError, KeyError, TypeError) as error:
            shot(udid, "04-failed")
            failed("the large build", str(error))
        finally:
            os.chmod(big_file, 0o644)

        # 6. A fetch cut short by the app closing is carried on by the next Install.
        try:
            publish(builds_dir, "com.example.big", big2, "Big App", "1.1", "2", big_path, BIG_SIZE, big_digest, 59, "A second large build.",
                    {"installed_size_bytes": 900 * MB})
            time.sleep(8.0)     # the note that a build was published goes by itself
            open_app(viewer, "com.example.big")
            wait_for("the big app's builds", lambda: viewer.find(identifier="builds.row." + big2), 20)
            viewer.tap_id("builds.row." + big2)
            wait_for("the second big build's screen", lambda: viewer.find(identifier="builds.detail.install"), 15)
            time.sleep(0.8)
            viewer.tap_id("builds.detail.install")
            wait_for("the question", lambda: viewer.find(label="This is a large download"), 10)
            time.sleep(0.5)
            tap_node(viewer, alert_button(viewer, "Install"))
            wait_for("some of it to arrive", lambda: (part(big2) or 0) > BIG_SIZE // 10, 60, every=0.05)
            run(["xcrun", "simctl", "terminate", udid, BUNDLE])
            time.sleep(1.0)
            left = part(big2)
            with open(os.path.join(caches, "build-" + "f" * 32 + ".ipa"), "wb") as handle:
                handle.write(b"left by a build the Mac no longer offers")
            run(["xcrun", "simctl", "launch", udid, BUNDLE])
            wait_for("the list of Macs", lambda: viewer.find(identifier="home.connect"), 30)
            viewer.tap_id("home.connect")
            wait_for("the Mac's menu", lambda: viewer.find(identifier="hub.builds"), 40)
            time.sleep(3.0)
            check("on connecting, what is left of builds the Mac no longer offers is removed and the rest is kept",
                  part("f" * 32) is None and part(big2) == left and part(big) == BIG_SIZE, f"{part('f' * 32)}, {part(big2)}, {part(big)}")
            open_app(viewer, "com.example.big")
            wait_for("the big app's builds", lambda: viewer.find(identifier="builds.row." + big2), 20)
            viewer.tap_id("builds.row." + big2)
            wait_for("the second big build's screen", lambda: viewer.find(identifier="builds.detail.install"), 15)
            time.sleep(0.8)
            before_sending = sending("Big App 1.1")
            seen = len(events(host_log))
            viewer.tap_id("builds.detail.install")
            wait_for("the question", lambda: viewer.find(label="This is a large download"), 10)
            time.sleep(0.5)
            shot(udid, "11-carry-on-question")
            said = texts(viewer.tree())
            tap_node(viewer, alert_button(viewer, "Install"))
            handed = wait_for("the second big build to be handed to iOS", lambda: event(host_log, "installRequested", after=seen), 180)
            check("a fetch cut short by the app closing is carried on by the next Install, which says how much is still to come",
                  (left or 0) > BIG_SIZE // 10 and "of it is still to come" in said and handed.get("build") == "2"
                  and sending("Big App 1.1") == before_sending == 1 and part(big2) == BIG_SIZE,
                  f"{left} bytes were left; starts from nothing: {before_sending} then {sending('Big App 1.1')}")
        except (TimeoutError, RuntimeError, KeyError, TypeError) as error:
            shot(udid, "11-failed")
            failed("a fetch cut short by the app closing", str(error))

        # 7. Storage: a build that cannot fit is refused; one that would leave little is asked about.
        try:
            time.sleep(7.5)
            open_app(viewer, "com.example.huge")
            wait_for("the huge build's screen", lambda: viewer.find(identifier="builds.detail.install"), 15)
            time.sleep(0.8)
            seen = len(events(host_log))
            viewer.tap_id("builds.detail.install")
            problem = wait_for("the refusal", lambda: viewer.find(identifier="builds.problem"), 10)
            time.sleep(0.6)
            shot(udid, "12-refused")
            said = texts(problem)
            match = re.search(r"this device has ([\d.,]+) (MB|GB|TB)", said)
            check("a build there is no room for is refused before anything is fetched, with what it needs and what the device has",
                  "Not enough storage" in said and match is not None and part(huge) is None and viewer.find(identifier="builds.fetching") is None
                  and sending("Huge App") == 0, said)
            viewer.tap_id("builds.problem.dismiss")
            time.sleep(0.8)
            check("Dismiss sets the refusal aside", viewer.find(identifier="builds.problem") is None)
            free = float(match.group(1).replace(",", "")) * {"MB": MB, "GB": 1000 * MB, "TB": 1_000_000 * MB}[match.group(2)]
            tight = "9" * 32
            publish(builds_dir, "com.example.tight", tight, "Tight App", "1.0", "1", small_path, len(small), small_digest, 61, "Leaves little room.",
                    {"installed_size_bytes": int(free - 500 * MB)})
            time.sleep(8.0)
            open_app(viewer, "com.example.tight")
            wait_for("the tight build's screen", lambda: viewer.find(identifier="builds.detail.install"), 15)
            time.sleep(0.8)
            viewer.tap_id("builds.detail.install")
            wait_for("the question", lambda: viewer.find(label="Storage will be nearly full"), 10)
            time.sleep(0.5)
            shot(udid, "13-tight-question")
            said = texts(viewer.tree())
            check("an install that would leave under 1 GB free is asked about first, with what would be left",
                  re.search(r"That leaves about [\d.,]+ (MB|KB|bytes) free on this device", said) is not None,
                  (re.search(r"Tight App 1.0 \(1\) is [^|]*", said) or [""])[0])
            tap_node(viewer, alert_button(viewer, "Cancel"))
            time.sleep(1.0)
            check("Cancel at that question fetches nothing", part(tight) is None and viewer.find(identifier="builds.fetching") is None)
        except (TimeoutError, RuntimeError, KeyError, TypeError) as error:
            shot(udid, "12-failed")
            failed("storage", str(error))
    finally:
        if hosting is not None:
            e2e.stop(hosting)
        for child in e2e.children:
            if child.poll() is None:
                child.kill()
        e2e.delete(udid)
        # The made-up builds are most of a gigabyte: they go whatever else is kept.
        for name in ("big.ipa", "builds", "AXeMirror-build"):
            path = os.path.join(WORK, name)
            if os.path.isdir(path):
                shutil.rmtree(path, ignore_errors=True)
            elif os.path.exists(path):
                os.remove(path)
    bad = [name for ok, name in e2e.results if not ok]
    print(f"\n{len(e2e.results) - len(bad)} passed, {len(bad)} failed", flush=True)
    if os.environ.get("AXE_MIRROR_E2E_KEEP") == "1" or bad:
        print(f"Logs and pictures are in {WORK}", flush=True)
    else:
        shutil.rmtree(WORK, ignore_errors=True)
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
