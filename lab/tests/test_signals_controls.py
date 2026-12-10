import json
import unittest
from pathlib import Path
from unittest import mock

from dcxlab import control_policy
from dcxlab.can import CanFrame
from dcxlab.control_policy import AutoAccess, check_frame, controls, evaluate_control
from dcxlab.discover import find_candidates
from dcxlab.ecu_sim import CATALOG_LENGTHS, BroadcastGenerator, StateNode, apply_switch, build_vehicle
from dcxlab.policy import Target
from dcxlab.signals import Layout, StatusTracker, catalog
from dcxlab.vbus import VirtualBus

ROOT = Path(__file__).resolve().parents[2]
PARKED = {"vehicle_speed": (0.0, "simulated"), "gear_position": (0, "simulated"), "epb_state": (1, "simulated")}


class Recorder:
    name = "recorder"

    def __init__(self, profile="simulator"):
        self.frames = []
        self.tracker = StatusTracker(profile)

    def on_frame(self, frame, bus):
        self.frames.append(frame)
        self.tracker.feed(frame.can_id, frame.data, frame.timestamp)

    def tick(self, now, bus):
        pass


def sim_bus():
    bus = VirtualBus()
    state, _ecus = build_vehicle()
    bus.attach(StateNode(state))
    bus.attach(BroadcastGenerator(state))
    rec = Recorder()
    bus.attach(rec)
    return bus, state, rec


class CatalogTests(unittest.TestCase):
    def test_vehicle_profile_is_empty_until_verified(self):
        for sig in catalog().values():
            self.assertIsNone(sig.layout("vehicle"), sig.id)
            self.assertEqual(sig.vehicle_verification, "unknown", sig.id)

    def test_simulator_layouts_fit_their_frames(self):
        for sig in catalog().values():
            lay = sig.layout("simulator")
            self.assertIsNotNone(lay, sig.id)
            size = CATALOG_LENGTHS.get(lay.can_id, 8)
            self.assertLessEqual(lay.byte + lay.nbytes, size, sig.id)

    def test_controls_reference_signals_and_have_no_vehicle_frames(self):
        doc = json.loads((ROOT / "data" / "control_catalog.json").read_text(encoding="utf-8"))
        ids = set(catalog())
        for c in doc["controls"]:
            self.assertIn(c["readback"], ids, c["id"])
            self.assertIsNone(c["vehicle_frame"], c["id"])
            self.assertNotEqual(c["status"], "vehicle_verified", c["id"])
            for p in c["preconditions"]:
                self.assertIn(p, doc["preconditions"], c["id"])
        self.assertIn("eas_hold_at_speed", {r["id"] for r in doc["refused"]})

    def test_layout_round_trip(self):
        signed = Layout("HS", 0x100, 1, 0, 8, "big", True, 1, 0)
        data = bytearray(4)
        signed.encode_into(data, -5)
        self.assertEqual(signed.decode(bytes(data)), -5)
        bit = Layout("HS", 0x100, 0, 3, 1, "big", False, 1, 0)
        bit.encode_into(data, 1)
        self.assertEqual(data[0], 0x08)
        word = Layout("HS", 0x100, 2, 0, 16, "little", False, 0.1, -40)
        word.encode_into(data, 21.5)
        self.assertAlmostEqual(word.decode(bytes(data)), 21.5)


class SimulatorTests(unittest.TestCase):
    def test_status_decodes_from_catalog_frames(self):
        bus, state, rec = sim_bus()
        bus.run(3)
        t = rec.tracker
        self.assertEqual(catalog()["gear_position"].label(t.value("gear_position")), "P")
        self.assertEqual(catalog()["epb_state"].label(t.value("epb_state")), "På")
        state.doors["tailgate"] = 1
        bus.run(0.5)
        self.assertEqual(catalog()["tailgate"].label(t.value("tailgate")), "Åpen")

    def test_simulated_car_keeps_its_own_speed_limits(self):
        bus, state, rec = sim_bus()
        bus.run(1)
        bus.send(CanFrame(0x6F0, bytes([3])), None)
        bus.run(4)
        self.assertEqual(rec.tracker.value("eas_height_mode"), 1)
        self.assertLess(rec.tracker.value("eas_height_fl"), -40)
        state.speed_kmh = 60
        state.eas_mode = 0
        apply_switch(state, 0x6F0, 3)
        self.assertEqual(state.eas_mode, 0)  # access refused at speed by the car itself


class ControlPolicyTests(unittest.TestCase):
    def test_vehicle_needs_verified_recording(self):
        d = evaluate_control("eas_access", Target.VEHICLE, PARKED, True)
        self.assertFalse(d.allowed)
        self.assertIn("unrecorded", d.reason)

    def test_vehicle_needs_verified_signals_for_preconditions(self):
        verified = dict(control_policy.controls())
        ctl = dict(verified["eas_access"], status="vehicle_verified",
                   vehicle_frame={"bus": "HS", "can_id": "0x2F4", "data": "03", "repeat": 1, "interval_ms": 50,
                                  "counter_or_checksum": False, "other_sender": False})
        verified["eas_access"] = ctl
        with mock.patch.object(control_policy, "controls", return_value=verified):
            d = evaluate_control("eas_access", Target.VEHICLE, PARKED, True)
            self.assertFalse(d.allowed)
            self.assertTrue(all("ikke verifisert" in f for f in d.failed))
            real = {k: (v, "verified") for k, (v, _x) in PARKED.items()}
            self.assertTrue(evaluate_control("eas_access", Target.VEHICLE, real, True).allowed)
            ctl["vehicle_frame"] = dict(ctl["vehicle_frame"], other_sender=None)
            self.assertIn("annen modul", evaluate_control("eas_access", Target.VEHICLE, real, True).reason)
            ctl["vehicle_frame"] = dict(ctl["vehicle_frame"], other_sender=False, can_id="0x7E0")
            self.assertIn("diagnose-ID", evaluate_control("eas_access", Target.VEHICLE, real, True).reason)

    def test_simulator_rules(self):
        self.assertTrue(evaluate_control("eas_access", Target.SIMULATOR, PARKED, True).allowed)
        self.assertFalse(evaluate_control("eas_access", Target.SIMULATOR, PARKED, False).allowed)
        moving = dict(PARKED, vehicle_speed=(30.0, "simulated"))
        self.assertEqual(evaluate_control("eas_access", Target.SIMULATOR, moving, True).failed, ("speed_zero er ikke oppfylt",))
        self.assertFalse(evaluate_control("eas_hold_at_speed", Target.SIMULATOR, PARKED, True).allowed)
        self.assertFalse(evaluate_control("eas_access", Target.SIMULATOR, PARKED, True, now=10.0,
                                          last_sent={"eas_access": 9.0}).allowed)

    def test_heater_needs_outdoor_confirmation(self):
        self.assertFalse(evaluate_control("ffbh_start", Target.SIMULATOR, PARKED, True).allowed)
        self.assertTrue(evaluate_control("ffbh_start", Target.SIMULATOR, PARKED, True, frozenset({"outdoors"})).allowed)

    def test_auto_access_fires_once_per_parking(self):
        driving = dict(PARKED, gear_position=(3, "simulated"))
        auto = AutoAccess(enabled=True)
        fired = [auto.update(Target.SIMULATOR, s) for s in (PARKED, driving, PARKED, PARKED, driving, PARKED)]
        self.assertEqual(fired, [False, False, True, False, False, True])
        self.assertFalse(AutoAccess(enabled=False).update(Target.SIMULATOR, PARKED))
        late = AutoAccess()
        late.update(Target.SIMULATOR, driving)
        late.update(Target.SIMULATOR, PARKED)
        late.enabled = True
        self.assertFalse(late.update(Target.SIMULATOR, PARKED), "turning it on while parked must not lower the car")
        missing = AutoAccess(enabled=True)
        missing.update(Target.SIMULATOR, {"vehicle_speed": (0.0, "simulated")})
        self.assertFalse(missing.update(Target.SIMULATOR, PARKED), "missing signals must not arm it")
        unverified = {k: (v, "unknown") for k, (v, _x) in PARKED.items()}
        self.assertFalse(AutoAccess(enabled=True).update(Target.VEHICLE, unverified))


class FrameFactTests(unittest.TestCase):
    def test_real_frames_need_counter_and_sender_facts(self):
        frame = {"bus": "MS", "can_id": "0x123", "data": "01", "repeat": 1, "interval_ms": 50}
        self.assertIsNone(check_frame(frame))
        self.assertEqual(check_frame(frame, real=True), "ukjent om meldingen har teller eller sjekksum")
        self.assertEqual(check_frame(dict(frame, counter_or_checksum=True, other_sender=False), real=True),
                         "meldingen har teller eller sjekksum")
        self.assertEqual(check_frame(dict(frame, counter_or_checksum=False, other_sender=True), real=True),
                         "en annen modul sender samme ID")
        self.assertIsNone(check_frame(dict(frame, counter_or_checksum=False, other_sender=False), real=True))

    def test_simulator_ids_avoid_known_jlr_ids(self):
        findings = json.loads((ROOT / "docs/research/signal_findings.json").read_text())["findings"]
        known = set()
        for f in findings:
            for part in str(f.get("can_id") or "").replace("/", " ").split():
                if part.startswith("0x") and len(part) <= 5:
                    known.add(int(part, 16))
        sim_ids = {int(s.layout("simulator").can_id) for s in catalog().values() if s.layout("simulator")}
        sim_ids |= {int(c["simulator_frame"]["can_id"], 16) for c in controls().values() if c.get("simulator_frame")}
        self.assertFalse(sim_ids & known, f"synthetic IDs collide with known JLR IDs: {sorted(hex(i) for i in sim_ids & known)}")


class CandidateTests(unittest.TestCase):
    def test_sibling_candidates_are_hypotheses_and_never_decoded(self):
        doc = json.loads((ROOT / "data/signal_catalog.json").read_text())
        total = 0
        for s in doc["signals"]:
            self.assertIsNone(s["vehicle"], f"{s['id']} must not decode on the car before it is verified")
            for c in s.get("vehicle_candidates", []):
                total += 1
                self.assertEqual(c["level"], "hypothesis")
                self.assertIn(c["source_level"], ("documented", "probable", "hypothesis"))
                self.assertTrue(c["sources"])
        self.assertGreater(total, 50)


class DiscoverTests(unittest.TestCase):
    def test_marked_door_is_top_candidate(self):
        bus, state, rec = sim_bus()
        markers = []
        bus.run(2)
        for _ in range(4):
            state.doors["door_rl"] ^= 1
            markers.append(bus.now)
            bus.run(3)
        best = find_candidates(rec.frames, markers)[0]
        self.assertEqual((best.can_id, best.byte, best.bit), (0x6A0, 0, 2))
        self.assertEqual(best.marker_hits, 4)


class VectorTests(unittest.TestCase):
    def test_control_vectors_are_current(self):
        from dcxlab.vectors import control_vectors

        stored = json.loads((ROOT / "spec" / "test-vectors" / "control_policy_v2.json").read_text(encoding="utf-8"))
        self.assertEqual(stored, json.loads(json.dumps(control_vectors(), ensure_ascii=False)))


if __name__ == "__main__":
    unittest.main()
