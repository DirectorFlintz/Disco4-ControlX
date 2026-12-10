import json
import unittest
from pathlib import Path

from dcxlab.policy import Level, Target, classify, evaluate

VEC = Path(__file__).resolve().parents[2] / "spec" / "test-vectors" / "policy_v1.json"


class PolicyTests(unittest.TestCase):
    def v(self, tx, hexreq):
        return evaluate(Target.VEHICLE, tx, bytes.fromhex(hexreq))

    def test_obd_reads_allowed(self):
        for req in ("0100", "010C", "03", "07", "0A", "0902", "0600"):
            self.assertTrue(self.v(0x7DF, req).allowed, req)

    def test_writes_always_blocked_on_vehicle(self):
        for req in ("04", "08", "2701", "2EF19000", "310101FF", "1101", "14FFFFFF", "3401", "3601", "37",
                    "8502", "2801", "1002", "1003", "2F", "23", "3D", "2C"):
            d = self.v(0x7E0, req)
            self.assertFalse(d.allowed, req)

    def test_manufacturer_reads_need_verified_address(self):
        self.assertTrue(self.v(0x7E0, "22F190").allowed)
        self.assertFalse(self.v(0x6A0, "22F188").allowed)
        self.assertTrue(evaluate(Target.VEHICLE, 0x6A0, bytes.fromhex("22F188"), frozenset({0x6A0})).allowed)

    def test_functional_only_for_obd(self):
        self.assertFalse(self.v(0x7DF, "22F190").allowed)

    def test_response_ids_not_valid_targets(self):
        self.assertFalse(self.v(0x7E8, "0105").allowed)

    def test_malformed(self):
        self.assertFalse(self.v(0x7E0, "").allowed)
        self.assertFalse(self.v(0x7E0, "22F1").allowed)
        self.assertFalse(self.v(0x7E0, "1914FF").allowed)
        self.assertFalse(self.v(0x7E0, "3E01").allowed)
        self.assertFalse(self.v(0x7E0, "0105AABBCCDDEEFF").allowed)

    def test_simulator_allows_everything(self):
        self.assertTrue(evaluate(Target.SIMULATOR, 0x6A0, bytes.fromhex("2701")).allowed)

    def test_levels(self):
        self.assertEqual(classify(bytes.fromhex("010C"))[0], Level.L1_STANDARD_READ)
        self.assertEqual(classify(bytes.fromhex("22F190"))[0], Level.L2_MANUFACTURER_READ)
        self.assertEqual(classify(bytes.fromhex("14FFFFFF"))[0], Level.L3_SERVICE)
        self.assertEqual(classify(bytes.fromhex("2701"))[0], Level.BLOCKED)

    def test_exhaustive_first_byte(self):
        """Every possible SID: only the known read services may pass on the vehicle."""
        allowed_sids = set()
        for sid in range(256):
            for tail in (b"", b"\x01", b"\x02\xff", b"\xf1\x90", b"\x80"):
                if self.v(0x7E0, (bytes([sid]) + tail).hex()).allowed:
                    allowed_sids.add(sid)
        self.assertEqual(allowed_sids, {0x01, 0x02, 0x03, 0x06, 0x07, 0x09, 0x0A, 0x10, 0x19, 0x22, 0x3E})

    @unittest.skipUnless(VEC.exists(), "vectors not generated")
    def test_vectors(self):
        for case in json.loads(VEC.read_text()):
            d = evaluate(Target(case["target"]), case["tx_id"], bytes.fromhex(case["request"]))
            self.assertEqual(d.allowed, case["allowed"], case)
            self.assertEqual(d.level.value, case["level"], case)


if __name__ == "__main__":
    unittest.main()
