import unittest

from dcxlab import isotp, obd, uds


class IsoTpTests(unittest.TestCase):
    def test_single_frame(self):
        self.assertEqual(isotp.segment(b"\x01\x0c"), [bytes([0x02, 0x01, 0x0C, 0xAA, 0xAA, 0xAA, 0xAA, 0xAA])])

    def test_multi_frame_roundtrip(self):
        for n in (8, 13, 20, 62, 300, 4095):
            payload = bytes(i & 0xFF for i in range(n))
            frames = isotp.segment(payload)
            r = isotp.Reassembler()
            results = [r.feed(f) for f in frames]
            self.assertEqual(results[0], "FC")
            self.assertEqual(results[-1], payload)

    def test_sequence_wraps(self):
        frames = isotp.segment(bytes(200))
        sns = [f[0] & 0x0F for f in frames[1:]]
        self.assertEqual(sns[:17], [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 0, 1])

    def test_sequence_error(self):
        frames = isotp.segment(bytes(30))
        r = isotp.Reassembler()
        r.feed(frames[0])
        with self.assertRaises(isotp.IsoTpError):
            r.feed(frames[2])

    def test_limits(self):
        with self.assertRaises(isotp.IsoTpError):
            isotp.segment(b"")
        with self.assertRaises(isotp.IsoTpError):
            isotp.segment(bytes(4096))


class ObdTests(unittest.TestCase):
    def test_dtc_codec(self):
        for code in ("P0087", "P2002", "C1A20", "B1234", "U0100", "P3FFF"):
            self.assertEqual(obd.decode_dtc(*obd.encode_dtc(code)), code)
        self.assertEqual(obd.decode_dtc(0x01, 0x33), "P0133")
        self.assertEqual(obd.decode_dtc(0xC1, 0x00), "U0100")

    def test_mode01_rpm(self):
        self.assertEqual(obd.decode_mode01(bytes([0x41, 0x0C, 0x1A, 0xF8])), (0x0C, 1726.0))

    def test_mode01_coolant_and_voltage(self):
        self.assertEqual(obd.decode_mode01(bytes([0x41, 0x05, 0x7B]))[1], 83)
        self.assertAlmostEqual(obd.decode_mode01(bytes([0x41, 0x42, 0x31, 0x2D]))[1], 12.589)

    def test_supported_bitmap(self):
        pids = obd.decode_supported_pids(0x00, bytes([0xBE, 0x1F, 0xA8, 0x13]))
        self.assertEqual(pids[:6], [0x01, 0x03, 0x04, 0x05, 0x06, 0x07])
        self.assertIn(0x20, pids)

    def test_mode03(self):
        self.assertEqual(obd.decode_mode03(bytes([0x43, 0x02, 0x00, 0x87, 0x20, 0x02])), ["P0087", "P2002"])

    def test_encode_inverse(self):
        for pid, d in obd.pid_catalog().items():
            v = (d.decode(bytes([0x12, 0x34])))
            self.assertAlmostEqual(d.decode(d.encode(v)), v, places=6, msg=f"PID {pid:02X}")


class UdsTests(unittest.TestCase):
    def test_parse_dtc_by_status(self):
        resp = bytes([0x59, 0x02, 0xFF, 0x00, 0x87, 0x16, 0x09, 0x20, 0x02, 0x00, 0x2C])
        mask, dtcs = uds.parse_dtc_by_status(resp)
        self.assertEqual(mask, 0xFF)
        self.assertEqual([d.code for d in dtcs], ["P0087-16", "P2002-00"])
        self.assertTrue(dtcs[0].active and dtcs[0].confirmed)
        self.assertIn("pendingDTC", dtcs[1].status_flags)

    def test_negative(self):
        r = bytes([0x7F, 0x22, 0x31])
        self.assertTrue(uds.is_negative(r))
        self.assertEqual(uds.describe_negative(r), "ReadDataByIdentifier: requestOutOfRange")

    def test_read_did(self):
        self.assertEqual(uds.read_did_request(0xF190, 0xF188).hex(), "22f190f188")
        self.assertEqual(uds.parse_read_did(bytes([0x62, 0xF1, 0x90]) + b"ABC"), {0xF190: b"ABC"})


if __name__ == "__main__":
    unittest.main()
