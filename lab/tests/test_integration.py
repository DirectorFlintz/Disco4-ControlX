"""End-to-end in simulation: link client <-> gateway emulator <-> virtual bus <-> simulated ECUs."""
import struct
import unittest

from dcxlab import link, obd, uds
from dcxlab.diag_client import DiagClient
from dcxlab.ecu_sim import BroadcastGenerator, StateNode, VehicleState, build_vehicle
from dcxlab.gateway_emu import connect_pair, handshake
from dcxlab.link import DiagRequest, DiagResponse, DiagStatus, MsgType
from dcxlab.vbus import VirtualBus


def diag(gw, cl, tx, rx, req, corr=1):
    cl.emit(MsgType.DIAG_REQUEST, DiagRequest(corr, 0, tx, rx, 500, req).encode())
    return DiagResponse.decode(cl.take(MsgType.DIAG_RESPONSE)[-1].payload)


class SimulatedVehicleTests(unittest.TestCase):
    def setUp(self):
        self.bus = VirtualBus()
        self.state, self.ecus = build_vehicle()
        self.bus.attach(StateNode(self.state))
        for e in self.ecus:
            self.bus.attach(e)
        self.t = DiagClient()

    def test_functional_obd_both_ecm_and_tcm_answer(self):
        rs = self.t.request(self.bus, 0x7DF, range(0x7E8, 0x7F0), bytes([0x01, 0x00]), collect_all=True)
        self.assertEqual(sorted(r.rx_id for r in rs), [0x7E8, 0x7E9])

    def test_multiframe_vin(self):
        r = self.t.request(self.bus, 0x7E0, 0x7E8, bytes([0x22, 0xF1, 0x90]))
        self.assertEqual(uds.parse_read_did(r.response), {0xF190: b"DCXSIMULATOR00001"})

    def test_unknown_did_nrc(self):
        r = self.t.request(self.bus, 0x7E0, 0x7E8, bytes([0x22, 0x12, 0x34]))
        self.assertEqual(uds.describe_negative(r.response), "ReadDataByIdentifier: requestOutOfRange")

    def test_warmup_over_time(self):
        c0 = obd.decode_mode01(self.t.request(self.bus, 0x7E0, 0x7E8, b"\x01\x05").response)[1]
        self.bus.run(120)
        c1 = obd.decode_mode01(self.t.request(self.bus, 0x7E0, 0x7E8, b"\x01\x05").response)[1]
        self.assertGreater(c1, c0 + 5)

    def test_silent_module_times_out(self):
        r = self.t.request(self.bus, 0x7E5, 0x7ED, b"\x01\x00", timeout=0.1)
        self.assertFalse(r.ok)
        self.assertEqual(r.error, "timeout")


class GatewayEmulatorTests(unittest.TestCase):
    def setUp(self):
        self.gw, self.cl = connect_pair()

    def test_requires_auth(self):
        self.cl.emit(MsgType.MODE_SET, b"\x02")
        code, _ = link.decode_error(self.cl.take(MsgType.ERROR)[-1].payload)
        self.assertEqual(code, link.ErrorCode.NOT_AUTHENTICATED)

    def test_wrong_psk_rejected(self):
        gw, cl = connect_pair(psk_client=b"\x99" * 32)
        self.assertFalse(handshake(gw, cl))
        cl.emit(MsgType.MODE_SET, b"\x02")
        self.assertTrue(cl.take(MsgType.ERROR))

    def test_diag_read_through_gateway(self):
        self.assertTrue(handshake(self.gw, self.cl))
        self.cl.emit(MsgType.MODE_SET, b"\x02")
        self.assertEqual(self.cl.take(MsgType.MODE_STATE)[-1].payload[0], 2)
        r = diag(self.gw, self.cl, 0x7E0, 0x7E8, b"\x01\x0c")
        self.assertEqual(r.status, DiagStatus.OK)
        self.assertEqual(r.rx_id, 0x7E8)
        self.assertGreater(obd.decode_mode01(r.response)[1], 500)

    def test_wrong_mode(self):
        handshake(self.gw, self.cl)
        r = diag(self.gw, self.cl, 0x7E0, 0x7E8, b"\x01\x0c")
        self.assertEqual(r.status, DiagStatus.WRONG_MODE)

    def test_gateway_enforces_policy_even_if_app_does_not(self):
        handshake(self.gw, self.cl)
        self.cl.emit(MsgType.MODE_SET, b"\x02")
        before = len(self.gw.bus.log)
        for req in (b"\x14\xff\xff\xff", b"\x27\x01", b"\x2e\xf1\x90\x00", b"\x31\x01\x01\x00", b"\x04"):
            r = diag(self.gw, self.cl, 0x7E0, 0x7E8, req)
            self.assertEqual(r.status, DiagStatus.POLICY_REJECTED, req.hex())
        diag_frames = [f for f in self.gw.bus.log[before:] if f.can_id in (0x7E0, 0x7DF)]
        self.assertEqual(diag_frames, [], "nothing may reach the bus")
        # simulated ECM still has its faults: clear was never executed
        _s, ecus = self.gw.state, None

    def test_passive_capture_streams_frames(self):
        handshake(self.gw, self.cl)
        self.cl.emit(MsgType.MODE_SET, b"\x01")
        self.gw.pump(0.2)
        recs = [r for m in self.cl.take(MsgType.CAN_FRAMES) for r in link.decode_can_frames(m.payload)]
        ids = {r.can_id for r in recs}
        self.assertIn(0x0A0, ids)
        self.assertGreater(len(recs), 20)

    def test_filters(self):
        handshake(self.gw, self.cl)
        self.cl.emit(MsgType.FILTER_SET, struct.pack("<BII", 1, 0x0B4, 0x7FF))
        self.cl.emit(MsgType.MODE_SET, b"\x01")
        self.gw.pump(0.2)
        recs = [r for m in self.cl.take(MsgType.CAN_FRAMES) for r in link.decode_can_frames(m.payload)]
        self.assertEqual({r.can_id for r in recs}, {0x0B4})

    def test_log_sync(self):
        handshake(self.gw, self.cl)
        self.cl.emit(MsgType.MODE_SET, b"\x01")
        self.gw.pump(0.1)
        n = len(self.gw.log)
        self.cl.emit(MsgType.LOG_SYNC_REQUEST, struct.pack("<I", 0))
        chunks = self.cl.take(MsgType.LOG_CHUNK)
        total = sum(c.payload[4] for c in chunks)
        self.assertEqual(total, n)
        self.assertEqual(struct.unpack("<I", self.cl.take(MsgType.LOG_SYNC_DONE)[-1].payload)[0], n)

    def test_small_mtu_end_to_end(self):
        gw, cl = connect_pair(max_payload=link.max_payload_for_mtu(23))
        self.assertTrue(handshake(gw, cl))
        cl.emit(MsgType.MODE_SET, b"\x02")
        r = diag(gw, cl, 0x7E0, 0x7E8, b"\x22\xf1\x90")
        self.assertEqual(uds.parse_read_did(r.response)[0xF190], b"DCXSIMULATOR00001")


class AnalysisTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        from dcxlab import analysis
        cls.analysis = analysis
        bus = VirtualBus()
        st = VehicleState()
        bus.attach(StateNode(st))
        gen = BroadcastGenerator(st)
        bus.attach(gen)
        ref = []

        class Probe:
            name = "probe"
            def on_frame(self, f, b): pass
            def tick(self, now, b):
                if int(now * 1000) % 100 == 0:
                    ref.append((now, st.rpm))
        bus.attach(Probe())
        bus.run(60)
        cls.frames, cls.ref = bus.log, ref

    def test_periods(self):
        stats = {s.can_id: s for s in self.analysis.id_stats(self.frames)}
        self.assertAlmostEqual(stats[0x0A0].period_ms, 10, delta=0.5)
        self.assertAlmostEqual(stats[0x3E8].period_ms, 1000, delta=5)

    def test_finds_counter_and_checksum(self):
        c = self.analysis.detect_counters(self.frames, 0x0A0)
        self.assertTrue(any(h.location == "byte 7 lo-nibble" for h in c))
        x = self.analysis.detect_xor_checksum(self.frames, 0x0A0)
        self.assertTrue(any(h.location == "byte 7 hi-nibble" for h in x), x)

    def test_correlation_recovers_rpm_encoding(self):
        cands = self.analysis.correlate_signal(self.frames, 0x0A0, self.ref)
        best = cands[0]
        self.assertEqual((best.start_byte, best.length, best.endian), (0, 2, "be"))
        self.assertAlmostEqual(best.scale, 0.25, delta=0.01)
        self.assertEqual(best.verification, "hypothesis")

    def test_state_diff(self):
        from dcxlab.can import CanFrame
        a = [CanFrame(0x300, bytes([0x00, 0x10]), i * 0.1) for i in range(10)]
        b = [CanFrame(0x300, bytes([0x04, 0x10]), i * 0.1) for i in range(10)]
        d = self.analysis.diff_states(a, b)
        self.assertEqual([(x.can_id, x.byte, x.bit, x.value_a, x.value_b) for x in d], [(0x300, 0, 2, 0, 1)])


class FuzzTests(unittest.TestCase):
    def test_fuzzers_find_no_crashes(self):
        from dcxlab import fuzz
        for fn in (fuzz.fuzz_link_decoder, fuzz.fuzz_isotp, fuzz.fuzz_simulated_ecus):
            rep = fn(3000)
            self.assertTrue(rep.ok, rep.crashes[:3])

    def test_fuzz_refuses_vehicle(self):
        from dcxlab import fuzz
        from dcxlab.policy import Target
        with self.assertRaises(PermissionError):
            fuzz.fuzz_simulated_ecus(1, target=Target.VEHICLE)


if __name__ == "__main__":
    unittest.main()
