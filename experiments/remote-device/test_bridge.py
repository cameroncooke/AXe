"""Tests for the bridge's own decisions: who may be served, which device records are taken, and
what is said about first-time pairing. Run with: python3 -B -m unittest discover experiments/remote-device"""

import argparse
import asyncio
import json
from pathlib import Path
import tempfile
import unittest

import bridge
import discovery
from discovery import NotPaired, device_record, forgotten
import server

HERE = Path(__file__).resolve().parent
VIEWER, DEVICE = "a" * 64, "b" * 64


class DeviceRecords(unittest.TestCase):
    def test_records_are_taken_or_refused_as_the_swift_side_does(self):
        """The same cases as Tests/DeveloperPairingTests.swift: the VPN host checks a record in
        Swift before this does, and one side taking what the other refuses would be found by
        nobody until a device could not be reached."""
        cases = json.loads((HERE / "fixtures/device-records.json").read_text())
        self.assertGreaterEqual(len(cases), 20)
        for case in cases:
            with self.subTest(case["what"]):
                try:
                    profile = device_record(case["text"])
                except (ValueError, KeyError, TypeError, UnicodeError):
                    profile = None
                self.assertEqual(profile is not None, case["valid"])
                if profile:
                    record = json.loads(case["text"])
                    self.assertEqual(profile["instance"], record["name"])
                    self.assertEqual(profile["port"], record["port"])
                    self.assertEqual(profile["txtData"], record["txt"])

    def test_a_field_given_twice_is_refused(self):
        with self.assertRaises(ValueError):
            device_record('{"name":"A","name":"B","port":49152,"txt":"AA=="}')


class Authorised(unittest.TestCase):
    def viewers(self, **item):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        file = Path(folder.name) / "viewers.json"
        file.write_text(json.dumps(dict(version=1, viewers=[dict(dict(id=VIEWER, vpnDeviceID=DEVICE), **item)])))
        return file

    def args(self, **given):
        return argparse.Namespace(**dict(dict(viewer=VIEWER, device_id=DEVICE, discover=False), **given))

    def test_a_session_is_bound_to_both_keys_from_pairing(self):
        file = self.viewers()
        self.assertTrue(server.authorized(self.args(), file))
        self.assertFalse(server.authorized(self.args(viewer="c" * 64), file))
        self.assertFalse(server.authorized(self.args(device_id="c" * 64), file))

    def test_a_device_is_found_over_its_vpn_only_when_its_app_says_it_sends_its_record(self):
        self.assertFalse(server.authorized(self.args(discover=True), self.viewers()))
        self.assertFalse(server.authorized(self.args(discover=True), self.viewers(hello=dict(features=["developerVPN", "pairingRelay"]))))
        self.assertTrue(server.authorized(self.args(discover=True), self.viewers(hello=dict(features=["developerVPN", "deviceDiscovery"]))))
        # A device Xcode already knows needs nothing of its app but the VPN.
        self.assertTrue(server.authorized(self.args(), self.viewers(hello=dict(features=["developerVPN"]))))

    def test_nobody_is_served_without_a_paired_viewer_when_the_device_has_to_be_found(self):
        self.assertFalse(server.authorized(self.args(viewer=None, discover=True)))
        self.assertTrue(server.authorized(self.args(viewer=None)))

    def test_a_list_that_cannot_be_read_serves_nobody(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        file = Path(folder.name) / "viewers.json"
        self.assertFalse(server.authorized(self.args(), file))
        file.write_text("{")
        self.assertFalse(server.authorized(self.args(), file))
        file.write_text(json.dumps(dict(version=2, viewers=[dict(id=VIEWER, vpnDeviceID=DEVICE)])))
        self.assertFalse(server.authorized(self.args(), file))


class PairingEvents(unittest.TestCase):
    def test_what_the_host_says_becomes_what_the_status_reads(self):
        said = server.pairing_event
        self.assertEqual(said("pair-offer", "listening"), ("pairing", dict(state="offered")))
        self.assertEqual(said("pair-offer", "withdrawn"), ("pairing", dict(state="withdrawn")))
        self.assertEqual(said("pair-complete", ""), ("pairing", dict(state="paired")))
        self.assertEqual(said("pair-failed", ""), ("pairing", dict(state="failed")))
        self.assertEqual(said("pair-settled", ""), ("pairing", dict(state="settled")))
        self.assertEqual(said("pair-unavailable", "No Xcode."), ("pairing", dict(state="unavailable", reason="No Xcode.")))

    def test_a_code_stays_text_so_that_it_keeps_a_leading_zero(self):
        name, fields = server.pairing_event("pair-code", "012345 Somebody's iPad")
        self.assertEqual((name, fields["state"], fields["code"]), ("pairing", "code", "012345"))
        self.assertEqual(fields["name"], "Somebody's iPad")
        self.assertEqual(json.loads(json.dumps(fields))["code"], "012345")
        self.assertNotIn("name", server.pairing_event("pair-code", "654321")[1])

    def test_a_code_with_the_devices_name_can_be_reported(self):
        # The event is printed with its fields as keywords, and one of them is called "name".
        import contextlib, io
        from discovery import event
        name, fields = server.pairing_event("pair-code", "012345 Somebody's iPad")
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            event(name, **fields)
        self.assertEqual(json.loads(out.getvalue()),
                         dict(event="pairing", state="code", code="012345", name="Somebody's iPad"))

    def test_only_digits_are_a_code(self):
        for detail in ["", "12ab56 iPad", "123 iPad", "1234567890123", "code 123456"]:
            with self.subTest(detail):
                self.assertIsNone(server.pairing_event("pair-code", detail))

    def test_other_lines_are_not_about_pairing(self):
        for kind in ["connected", "device-record", "pair-relay", "pairing-reply", "developer-service"]:
            with self.subTest(kind):
                self.assertIsNone(server.pairing_event(kind, "anything"))


class NetworkReports(unittest.IsolatedAsyncioTestCase):
    """The device's VPN says what network it is on, again every few seconds."""

    CELLULAR = "path online=true wifi=false cellular=true mobile=true"
    WIFI = "path online=true wifi=true cellular=false mobile=true"

    async def heard(self, front, line):
        lines = asyncio.Queue()
        lines.put_nowait(line)
        reading = asyncio.create_task(front.commands(lines))
        while not lines.empty():
            await asyncio.sleep(0)
        await asyncio.sleep(0)
        reading.cancel()
        await asyncio.gather(reading, return_exceptions=True)

    def front(self):
        front = bridge.Front.__new__(bridge.Front)
        front.path, front.mobile, front.heard = None, None, 0.0
        front.nudge = asyncio.Event()
        return front

    async def test_a_report_said_again_does_not_ask_the_device_again_and_a_change_does(self):
        front = self.front()
        await self.heard(front, self.CELLULAR)
        self.assertEqual(front.network(), "cellular")
        self.assertTrue(front.nudge.is_set())
        front.nudge.clear()
        await self.heard(front, self.CELLULAR)
        self.assertFalse(front.nudge.is_set())
        await self.heard(front, self.WIFI)
        self.assertEqual(front.network(), "wifi")
        self.assertTrue(front.nudge.is_set())

    async def test_a_report_not_heard_for_a_while_is_not_gone_by_until_it_is_said_again(self):
        front = self.front()
        await self.heard(front, self.CELLULAR)
        front.heard -= bridge.PATH_NEWS + 1
        self.assertIsNone(front.network())
        self.assertEqual(front.path, "cellular")
        front.nudge.clear()
        await self.heard(front, self.CELLULAR)
        self.assertEqual(front.network(), "cellular")
        self.assertFalse(front.nudge.is_set())


class Stale(unittest.IsolatedAsyncioTestCase):
    """Xcode still lists a device as paired, and what was saved about it no longer leads to it."""

    OWN = "CDD6A753-0D6C-481B-854C-CB4732E2ADC6"
    UDID = "00008160-0123456789ABCDEF"
    WIFI = "path online=true wifi=true cellular=false mobile=true"
    CELLULAR = "path online=true wifi=false cellular=true mobile=true"

    async def heard(self, relay, *messages):
        class Stream:
            pass

        async def lines():
            for message in messages:
                yield json.dumps({"processImagePath": "/Library/Apple/x/remotepairingd", "eventMessage": message}).encode()
        stream = Stream()
        stream.stdout = lines()
        with self.assertRaises(RuntimeError):
            await bridge.watch(stream, self.UDID, relay, self.OWN)

    def front(self, renewed):
        front = bridge.Front.__new__(bridge.Front)
        front.relay = bridge.Relay("127.0.0.1", None)

        class Advert:
            async def renew(_, relay):
                await self.heard(relay, *renewed)
        front.advert = Advert()
        return front

    REFUSED = f"Resolved bonjour advert {OWN} to identity nil, udid nil"
    MATCHED = f"Resolved bonjour advert {OWN} to identity associated with udid {UDID}"

    async def test_a_record_refused_twice_and_never_matched_is_stale(self):
        front = self.front([self.REFUSED])
        await self.heard(front.relay, self.REFUSED)
        with self.assertRaises(discovery.RecordStale):
            await asyncio.wait_for(front.recognising(patience=0.05), 2)

    async def test_the_daemon_that_knows_no_device_does_not_make_a_good_record_stale(self):
        # Measured with a good record: one daemon says nil, the other matches it 20 ms later.
        front = self.front([])
        await self.heard(front.relay, self.REFUSED, self.MATCHED)
        # It neither stops the relay nor ends, which would stop it too.
        with self.assertRaises(asyncio.TimeoutError):
            await asyncio.wait_for(front.recognising(patience=0.05), 0.4)
        # Matched only the second time.
        front = self.front([self.REFUSED, self.MATCHED])
        await self.heard(front.relay, self.REFUSED)
        # It neither stops the relay nor ends, which would stop it too.
        with self.assertRaises(asyncio.TimeoutError):
            await asyncio.wait_for(front.recognising(patience=0.05), 0.4)

    def found(self, renewed):
        """A device found over its VPN and matched, as it is once its session is settled."""
        front = self.front(renewed)
        front.udid, front.removed = self.UDID, asyncio.Event()
        front.removed.set()
        return front

    async def test_a_pairing_removed_while_the_vpn_is_up_ends_a_settled_session(self):
        # 30 December 2026: the device refused the pairing, the daemon removed its record, and
        # every advert after that matched nothing.
        with self.assertRaises(discovery.RecordStale):
            await asyncio.wait_for(self.found([self.REFUSED]).losing(patience=0.05), 2)

    async def test_another_devices_removed_record_leaves_a_settled_session_alone(self):
        # Still trusted: one daemon says nil, the other matches. Or the daemon says nothing.
        for renewed in ([self.REFUSED, self.MATCHED], []):
            with self.assertRaises(asyncio.TimeoutError):
                await asyncio.wait_for(self.found(renewed).losing(patience=0.05), 0.4)
        # Before the device is matched nothing is settled: pairing is already on offer.
        front = self.found([self.REFUSED])
        front.udid = None
        with self.assertRaises(asyncio.TimeoutError):
            await asyncio.wait_for(front.losing(patience=0.05), 0.4)

    async def test_a_session_whose_pairing_went_ends_the_worker_so_the_next_offers_it(self):
        fronting = server.Fronting(argparse.Namespace(udid=None, lan=None, discover=True, viewer=None, port=49151))
        fronting.route = "vpn /tmp/agent.sock"
        fronting.discover({"instance": self.OWN, "port": 49152})
        real = bridge.front

        async def front(args, records, commands, viewer):
            raise discovery.RecordStale("The device no longer has a pairing with this Mac.")

        async def other(args, records, commands, viewer):
            raise RuntimeError("Apple tunnel log stream stopped.")

        self.addCleanup(setattr, bridge, "front", real)
        bridge.front = front
        with self.assertRaises(discovery.RecordStale):
            await asyncio.wait_for(fronting.run(), 2)
        # Any other end of the relay leaves the worker running, waiting for the device.
        bridge.front = other
        fronting.discover({"instance": self.OWN, "port": 49152})
        with self.assertRaises(asyncio.TimeoutError):
            await asyncio.wait_for(fronting.run(), 0.4)

    async def test_a_daemon_that_says_nothing_is_not_evidence(self):
        front = self.front([])
        await self.heard(front.relay, "Resolved bonjour advert 00000000-0000-0000-0000-000000000000 to identity nil, udid nil")
        with self.assertRaises(asyncio.TimeoutError):
            await asyncio.wait_for(front.recognising(patience=0.01), 0.2)

    def test_only_a_device_on_wifi_that_names_no_pairing_service_in_time_is_missing_one(self):
        clock = [0]
        listing = server.Listing(now=lambda: clock[0])
        self.assertFalse(listing.missing(self.WIFI))
        listing.connected()
        clock[0] = 14
        self.assertFalse(listing.missing(self.WIFI))
        clock[0] = 15
        self.assertTrue(listing.missing(self.WIFI))
        clock[0] = 60
        self.assertFalse(listing.missing(self.WIFI), "said once a connection")
        # It named one.
        listing.connected()
        listing.ended()
        clock[0] = 120
        self.assertFalse(listing.missing(self.WIFI))
        # On mobile data nothing is concluded, and Wi-Fi is given its time from when it is joined.
        listing.connected()
        clock[0] = 200
        self.assertFalse(listing.missing(self.CELLULAR))
        clock[0] = 205
        self.assertFalse(listing.missing(self.WIFI))
        clock[0] = 215
        self.assertTrue(listing.missing(self.WIFI))

    async def test_a_device_with_no_pairing_stops_the_relay_unless_xcode_has_a_tunnel(self):
        for tunnels, stops in ([], True), ([dict(kind="tunnel", route=None)], False):
            front = bridge.Front.__new__(bridge.Front)
            front.relay = bridge.Relay("127.0.0.1", None)
            front.relay.live = tunnels
            lines = asyncio.Queue()
            lines.put_nowait("unlisted")
            lines.put_nowait("")
            with self.assertRaises(RuntimeError) as raised:
                await front.commands(lines)
            self.assertEqual(isinstance(raised.exception, discovery.RecordStale), stops)

    def test_only_an_app_that_can_be_found_over_its_vpn_is_looked_for_again(self):
        with tempfile.TemporaryDirectory() as folder:
            file = Path(folder) / "viewers.json"
            for features, able in (["developerVPN", "deviceDiscovery"], True), (["developerVPN"], False):
                file.write_text(json.dumps(dict(version=1, viewers=[
                    dict(id=VIEWER, vpnDeviceID=DEVICE, hello=dict(features=features))])))
                args = argparse.Namespace(viewer=VIEWER, device_id=DEVICE, udid=self.UDID, discover=False)
                self.assertEqual(server.rediscovers(args, file), able)
                args.udid = None
                self.assertFalse(server.rediscovers(args, file))

    async def test_the_bridge_forgets_the_record_and_stops(self):
        with tempfile.TemporaryDirectory() as folder:
            relay, record = Path(folder) / "relay", Path(folder) / "record.json"
            relay.write_text(f"#!/bin/sh\nexit {discovery.RECORD_STALE}\n")
            relay.chmod(0o755)
            record.write_text("{}")
            for owner, name, value in ((server.sys, "executable", str(relay)),
                                       (server, "profile_path", lambda udid: record)):
                self.addCleanup(setattr, owner, name, getattr(owner, name))
                setattr(owner, name, value)
            args = argparse.Namespace(udid=self.UDID, lan=None, discover=False, viewer=None)
            with self.assertRaises(discovery.RecordStale):
                await asyncio.wait_for(server.Fronting(args).run(), 10)
            self.assertFalse(record.exists())


class Forgotten(unittest.IsolatedAsyncioTestCase):
    """A bridge started for a device Xcode knew stops when Xcode has forgotten it: only on a
    list that was read and does not have it."""

    UDID = "00008160-0123456789ABCDEF"

    def listing(self, devices):
        async def output(*_args, **_kwargs):
            if isinstance(devices, BaseException):
                raise devices
            return json.dumps({"result": {"devices": devices}})
        original = discovery.output
        discovery.output = output
        self.addCleanup(setattr, discovery, "output", original)

    def device(self, pairing, udid=None):
        return {"properties": {"hardware": {"udid": udid or self.UDID, "reality": "physical"},
                               "connection": {"pairingState": pairing, "state": "unavailable"}}}

    async def test_a_paired_device_is_not_forgotten(self):
        self.listing([self.device("paired")])
        self.assertFalse(await forgotten(self.UDID))
        self.assertEqual(await discovery.connection_state(self.UDID), "unavailable")

    async def test_a_device_xcode_no_longer_lists_is_forgotten(self):
        self.listing([self.device("paired", udid="00008103-0123456789ABCDEF")])
        self.assertTrue(await forgotten(self.UDID))
        with self.assertRaises(NotPaired):
            await discovery.connection_state(self.UDID)

    async def test_a_device_listed_as_unpaired_is_forgotten(self):
        self.listing([self.device("unpaired")])
        self.assertTrue(await forgotten(self.UDID))

    async def test_a_list_that_could_not_be_read_says_nothing(self):
        for failure in (RuntimeError("devicectl failed"), asyncio.TimeoutError()):
            self.listing(failure)
            self.assertFalse(await forgotten(self.UDID))

    async def test_the_relay_stops_for_a_forgotten_device_and_for_nothing_else_it_did_not_stop_for_before(self):
        async def ends(error):
            raise error

        async def session(error, bootstrap):
            front = bridge.Front.__new__(bridge.Front)
            front.bootstrap = bootstrap
            front.session = [asyncio.create_task(ends(error))]
            await asyncio.wait(front.session)
            return front

        with self.assertRaises(NotPaired):
            (await session(NotPaired("forgotten"), bootstrap=False)).check()
        (await session(RuntimeError("a read failed"), bootstrap=False)).check()
        with self.assertRaises(RuntimeError):
            (await session(RuntimeError("a read failed"), bootstrap=True)).check()

    async def test_the_bridge_stops_when_its_relay_says_the_device_is_forgotten(self):
        with tempfile.TemporaryDirectory() as folder:
            relay = Path(folder) / "relay"
            relay.write_text(f"#!/bin/sh\nexit {discovery.NOT_PAIRED}\n")
            relay.chmod(0o755)
            original = server.sys.executable
            server.sys.executable = str(relay)
            self.addCleanup(setattr, server.sys, "executable", original)
            fronting = server.Fronting(argparse.Namespace(udid=self.UDID, lan=None, discover=False, viewer=None))
            with self.assertRaises(NotPaired):
                await asyncio.wait_for(fronting.run(), 10)

    async def test_a_record_removed_while_the_vpn_is_off_stops_the_relay_once_xcodes_list_agrees(self):
        import json
        import types

        class Stream:
            def __init__(self, rows):
                self.stdout = self.lines(rows)

            @staticmethod
            async def lines(rows):
                for row in rows:
                    yield json.dumps(row).encode()

        daemon = "/System/Library/PrivateFrameworks/RemotePairing.framework/remotepairingd"
        rows = [
            {"processImagePath": "/tmp/remotepairingd", "eventMessage": bridge.RECORD_REMOVED + ": x"},
            {"processImagePath": daemon, "eventMessage": "tunnel-1: something else"},
        ]
        relay = types.SimpleNamespace(home=object(), host="192.0.2.1", pending_instance=None,
                                      newest=None, adverts=set())
        said = []
        with self.assertRaises(RuntimeError):
            await bridge.watch(Stream(rows), self.UDID, relay, "own", removed=lambda: said.append(1))
        self.assertEqual(said, [])
        rows.append({"processImagePath": daemon, "eventMessage": bridge.RECORD_REMOVED + ": <private>"})
        with self.assertRaises(RuntimeError):
            await bridge.watch(Stream(rows), self.UDID, relay, "own", removed=lambda: said.append(1))
        self.assertEqual(said, [1])

        front = bridge.Front.__new__(bridge.Front)
        front.udid, front.removed = self.UDID, asyncio.Event()
        looks, real, sleep = [], bridge.forgotten, bridge.asyncio.sleep

        async def look(udid):
            looks.append(udid)
            return answers.pop(0)

        bridge.forgotten = look
        bridge.asyncio.sleep = lambda seconds: sleep(0)
        try:
            # Another device's record: this one is still paired, and the relay carries on.
            answers = [False]
            parting = asyncio.create_task(front.parting())
            front.removed.set()
            for _ in range(10):
                await sleep(0)
            self.assertFalse(parting.done())
            self.assertEqual(looks, [self.UDID])
            # One look that says forgotten is not taken for it: the list can be a moment behind.
            answers = [True, False]
            front.removed.set()
            for _ in range(10):
                await sleep(0)
            self.assertFalse(parting.done())
            answers = [True, True]
            front.removed.set()
            with self.assertRaises(NotPaired):
                await asyncio.wait_for(parting, 2)
        finally:
            bridge.forgotten, bridge.asyncio.sleep = real, sleep
            parting.cancel()

    async def test_a_list_that_makes_no_sense_says_nothing(self):
        self.listing([{"properties": {}}])
        self.assertFalse(await forgotten(self.UDID))


if __name__ == "__main__":
    unittest.main()
