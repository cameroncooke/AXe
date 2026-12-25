#!/usr/bin/env python3
"""End-to-end check of `axe remote` restarting the Mac's simulator service from the AXe Mirror app.

IT SHUTS DOWN EVERY SIMULATOR ON THIS MAC, which is what the feature does. Run it by hand, with
nothing else using a simulator. It is not part of `make e2e`.

A throwaway iPhone simulator is opened from the app, frozen, and restarted from the app's banner.
Frozen a second time, the banner also offers a restart of the simulator service. It proves:
  1. the service restart is offered only after a restart of the simulator from this device
  2. the app asks first, and Cancel leaves everything running
  3. Restart Service restarts CoreSimulatorService and the host boots the simulator again
  4. the host itself survives: the viewer, booted again, connects and is streamed the simulator

The viewer is a simulator too, so it goes down with the service; the script boots it again.
Environment: as scripts/e2e-mirror-frozen.py.
"""

import importlib.util
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, os.path.join(ROOT, "scripts", file))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


frozen = load("e2e_mirror_frozen", "e2e-mirror-frozen.py")
e2e = frozen.e2e


def service():
    return subprocess.run(["pgrep", "-f", "com.apple.CoreSimulator.CoreSimulatorService"], capture_output=True, text=True).stdout.split()


def freeze(udid, host_log):
    seen = len(e2e.events(host_log))
    frozen.signal_all(frozen.tree(udid), signal.SIGSTOP)
    e2e.wait_for("the host to say it is not answering", lambda: e2e.event(host_log, "unresponsive", after=seen), 90, every=1.0)


def main():
    work = tempfile.mkdtemp(prefix="axe-mirror-service-e2e.")
    print(f"Working folder: {work}", flush=True)
    axe = os.environ.get("AXE_BIN_PATH")
    if not axe:
        e2e.run(["swift", "build"], cwd=ROOT, timeout=3600)
        axe = os.path.join(e2e.run(["swift", "build", "--show-bin-path"], cwd=ROOT).stdout.strip(), "axe")
    viewer_app = os.environ.get("AXE_MIRROR_E2E_VIEWER_APP") or e2e.build_app("AXeMirror", "AXeMirror", "AXe Mirror.app", work)

    viewer_udid = e2e.simulator("AXe E2E Mirror Viewer", "AXE_MIRROR_E2E_VIEWER_UDID")
    for leftover in e2e.named("AXe E2E Mirror Service"):
        e2e.delete(leftover)
    host_udid = e2e.simulator("AXe E2E Mirror Service", "")
    e2e.scratch.append(host_udid)
    e2e.boot(viewer_udid)
    e2e.boot(host_udid)
    time.sleep(10)
    viewer = e2e.Simulator(axe, viewer_udid)
    e2e.run(["xcrun", "simctl", "uninstall", viewer_udid, e2e.VIEWER_BUNDLE], check=False)
    e2e.run(["xcrun", "simctl", "install", viewer_udid, viewer_app])
    e2e.run(["xcrun", "simctl", "launch", viewer_udid, e2e.VIEWER_BUNDLE])

    key, viewers = os.path.join(work, "host.key"), os.path.join(work, "viewers.json")
    identity = ["--key-file", key, "--viewers-file", viewers]
    pair_log = os.path.join(work, "pair.log")
    pairing = e2e.start([axe, "remote", "pair", "--json", "--name", "Service E2E Mac", *identity], pair_log, os.path.join(work, "pair.err"))
    code = e2e.wait_for("the pairing code", lambda: e2e.event(pair_log, "code"), 40)["code"]
    viewer.tap_id("home.pair")
    viewer.type_the_code()
    viewer.tap_id("pair.code")
    viewer.axe_run("type", code)
    viewer.tap_id("pair.submit")
    e2e.wait_for("the viewer to pair", lambda: e2e.event(pair_log, "paired"), 40)
    pairing.wait(timeout=15)
    viewer.tap_label("Done")

    host_log = os.path.join(work, "host.log")
    e2e.start([axe, "remote", "--no-builds", *identity], host_log, os.path.join(work, "host.err"))
    e2e.wait_for("the host to be ready", lambda: e2e.event(host_log, "ready"), 60)

    def open_host():
        seen = len(e2e.events(host_log))
        viewer.tap_id("home.connect")
        e2e.open_simulators(viewer)
        e2e.wait_for("the list of simulators", lambda: viewer.find(identifier="chooser.new"), 40)
        viewer.scroll_to("chooser.simulator." + host_udid)
        viewer.axe_run("tap", "--id", "chooser.simulator." + host_udid)
        e2e.wait_for("the stream to start", lambda: e2e.event(host_log, "streaming", after=seen), 90)
        time.sleep(4)

    open_host()
    freeze(host_udid, host_log)
    # On a busy Mac the app holds Restart back for a minute: the simulator may only be starved.
    e2e.wait_for("the banner", lambda: viewer.find(identifier="stream.restart"), 100)
    e2e.check("the service restart is not offered before the simulator has been restarted", viewer.find(identifier="stream.restartService") is None)
    seen = len(e2e.events(host_log))
    viewer.tap_id("stream.restart")
    e2e.wait_for("the simulator to be opened again", lambda: e2e.event(host_log, "simulatorSelected", after=seen), 300, every=1.0)
    e2e.wait_for("its stream", lambda: e2e.event(host_log, "streaming", after=seen), 60)
    time.sleep(6)

    freeze(host_udid, host_log)
    e2e.wait_for("the service restart in the banner", lambda: viewer.find(identifier="stream.restartService"), 100)
    e2e.passed("a restarted simulator that stops answering again is offered a restart of the simulator service")

    before = service()
    viewer.tap_id("stream.restartService")
    e2e.wait_for("the question", lambda: viewer.find(label="Restart Service"), 10)
    viewer.tap_label("Cancel")
    time.sleep(3)
    e2e.check("Cancel leaves the service and the simulators alone", service() == before and e2e.state_of(viewer_udid) == "Booted", f"service {before}")

    seen = len(e2e.events(host_log))
    started = time.time()
    viewer.tap_id("stream.restartService")
    e2e.wait_for("the question", lambda: viewer.find(label="Restart Service"), 10)
    try:
        viewer.tap_label("Restart Service")
    except Exception:       # the viewer is a simulator: it may be gone before the tap reports back
        pass
    e2e.wait_for("the service to be restarted", lambda: e2e.event(host_log, "simulatorServiceRestarted", after=seen), 90, every=1.0)
    e2e.check("Restart Service restarts CoreSimulatorService", service() and service() != before, f"{before} -> {service()}, {time.time() - started:.0f} s")
    e2e.wait_for("the simulator to be booted again", lambda: e2e.state_of(host_udid) == "Booted", 300, every=2.0)
    e2e.passed("the host boots the simulator again after the service restart", f"{time.time() - started:.0f} s")

    # The viewer went down with every other simulator. Booted again, it finds the same host.
    e2e.boot(viewer_udid)
    time.sleep(10)
    e2e.run(["xcrun", "simctl", "launch", viewer_udid, e2e.VIEWER_BUNDLE])
    time.sleep(3)
    open_host()
    e2e.check("the host carries on: the viewer connects and is streamed the simulator", viewer.find(identifier="stream.notResponding") is None)

    for child in list(e2e.children):
        e2e.stop(child)
    e2e.children.clear()
    for udid in e2e.scratch:
        e2e.delete(udid)
    e2e.run(["xcrun", "simctl", "shutdown", viewer_udid], check=False)
    shutil.rmtree(work, ignore_errors=True)
    passed = sum(1 for ok, _ in e2e.results if ok)
    print(f"\n{passed} of {len(e2e.results)} checks passed", flush=True)
    return 0 if passed == len(e2e.results) else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as error:      # a step that could not run: report it, clean up, fail
        print(f"FAIL  {error}", flush=True)
        for child in list(e2e.children):
            e2e.stop(child)
        for udid in e2e.scratch:
            frozen.signal_all(frozen.tree(udid), signal.SIGCONT)
            e2e.delete(udid)
        sys.exit(1)
