"""Policy v2 on the gateway: CONTROL_REQUEST/CONTROL_RESULT, the emulator, and the C catalog copy."""
import unittest

from dcxlab import link
from dcxlab.control_policy import SIGNAL_MAX_AGE_S, controls
from dcxlab.gateway_emu import GatewayEmulator, LinkClient, handshake
from dcxlab.link import ControlRequest, ControlResult, ControlStatus, MsgType
from dcxlab.policy import Target
from dcxlab.signals import StatusTracker
from dcxlab.vectors import CORE_DIR, control_catalog_c


def pair(target: Target) -> tuple[GatewayEmulator, LinkClient]:
    gw = GatewayEmulator(control_target=target)
    cl = LinkClient()
    gw.send, cl.send = cl.receive, gw.receive
    assert handshake(gw, cl)
    return gw, cl


def request(gw: GatewayEmulator, cl: LinkClient, control_id: str, confirm: int, flags: int = 0) -> ControlResult:
    cl.emit(MsgType.CONTROL_REQUEST, ControlRequest(confirm & 0xFFFF, confirm, flags, control_id).encode())
    return ControlResult.decode(cl.take(MsgType.CONTROL_RESULT)[-1].payload)


def diag_mode(gw: GatewayEmulator, cl: LinkClient) -> None:
    cl.emit(MsgType.MODE_SET, bytes([int(link.Mode.DIAG_READ)]))
    gw.bus.run(0.5)


class ControlPayloadTests(unittest.TestCase):
    def test_request_round_trip_and_limits(self):
        req = ControlRequest(9, 70000, int(link.Confirm.OUTDOORS), "eas_auto_access_on_park")
        self.assertEqual(ControlRequest.decode(req.encode()), req)
        for bad_id in ("", "x" * 33):
            with self.assertRaises(link.LinkError):
                ControlRequest(1, 1, 0, bad_id).encode()
        raw = bytearray(req.encode())
        raw[9] = 0x20
        with self.assertRaises(link.LinkError):
            ControlRequest.decode(bytes(raw))
        with self.assertRaises(link.LinkError):
            ControlRequest.decode(req.encode()[:-1])

    def test_result_round_trip(self):
        res = ControlResult(3, int(ControlStatus.PRECONDITION_FAILED), link.READBACK_UNKNOWN, "forutsetning ikke oppfylt")
        self.assertEqual(ControlResult.decode(res.encode()), res)


class GatewayControlTests(unittest.TestCase):
    def test_simulator_target_sends_catalog_frame_once_per_confirmation(self):
        gw, cl = pair(Target.SIMULATOR)
        gw.bus.run(0.5)
        self.assertEqual(request(gw, cl, "eas_access", 1).status, ControlStatus.WRONG_MODE)
        diag_mode(gw, cl)
        sent_before = sum(1 for f in gw.bus.log if f.can_id == 0x6F0)
        res = request(gw, cl, "eas_access", 2)
        self.assertEqual((res.status, res.message), (ControlStatus.SENT, "sendt"))
        self.assertEqual(res.readback, 1000)  # EAS mode 1 (Tilgang) x1000
        frames = [f for f in gw.bus.log if f.can_id == 0x6F0]
        self.assertEqual(len(frames) - sent_before, 1)
        self.assertEqual(frames[-1].data, b"\x03")
        self.assertEqual(request(gw, cl, "eas_access", 2).message, "mangler bekreftelse fra deg")
        self.assertEqual(request(gw, cl, "eas_access", 3).message, "sendt for under 2 s siden")
        gw.bus.run(2.5)
        self.assertEqual(request(gw, cl, "eas_access", 4).status, ControlStatus.SENT)

    def test_preconditions_and_refusals(self):
        gw, cl = pair(Target.SIMULATOR)
        diag_mode(gw, cl)
        res = request(gw, cl, "ffbh_start", 1)
        self.assertEqual(res.status, ControlStatus.PRECONDITION_FAILED)
        self.assertEqual(res.message, "forutsetning ikke oppfylt: du må bekrefte at bilen står ute")
        self.assertEqual(request(gw, cl, "ffbh_start", 2, int(link.Confirm.OUTDOORS)).status, ControlStatus.SENT)
        for cid in ("eas_hold_at_speed", "free_write", "nope", "eas_auto_access_on_park"):
            self.assertEqual(request(gw, cl, cid, 10).status, ControlStatus.POLICY_REJECTED, cid)

    def test_vehicle_target_sends_nothing(self):
        gw, cl = pair(Target.VEHICLE)
        diag_mode(gw, cl)
        before = len(gw.bus.log)
        for i, cid in enumerate(controls(), start=1):
            res = request(gw, cl, cid, i, int(link.Confirm.OUTDOORS))
            self.assertEqual(res.status, ControlStatus.POLICY_REJECTED, cid)
        sent = [f for f in gw.bus.log[before:] if 0x6F0 <= f.can_id <= 0x6F3]
        self.assertEqual(sent, [])

    def test_stale_signals_count_as_not_measured(self):
        tracker = StatusTracker("simulator")
        tracker.feed(0x0B4, bytes(8), 1.0)
        self.assertIn("vehicle_speed", tracker.state(1.0 + SIGNAL_MAX_AGE_S, SIGNAL_MAX_AGE_S))
        self.assertNotIn("vehicle_speed", tracker.state(1.1 + SIGNAL_MAX_AGE_S, SIGNAL_MAX_AGE_S))
        self.assertEqual(StatusTracker("vehicle").state(), {})  # no vehicle layout is known yet


class CatalogCopyTests(unittest.TestCase):
    def test_firmware_catalog_matches_json(self):
        """The gateway's compiled-in catalog must be regenerated whenever data/*.json changes."""
        header, source = control_catalog_c()
        self.assertEqual((CORE_DIR / "include" / "dcx_control_catalog.h").read_text(encoding="utf-8"), header,
                         "run: python3 -m dcxlab vectors")
        self.assertEqual((CORE_DIR / "src" / "dcx_control_catalog.c").read_text(encoding="utf-8"), source,
                         "run: python3 -m dcxlab vectors")


if __name__ == "__main__":
    unittest.main()
