"""slcan bridge: framing, the listen-only TX guard, and DiagClient over a fake CANable."""
import unittest

from dcxlab import isotp
from dcxlab.can import CanFrame
from dcxlab.diag_client import DiagClient
from dcxlab.slcan import SlcanBus, encode_frame, parse_line


class FakeCanable:
    """In-memory slcan device for tests. `responder(tx_frame) -> list[CanFrame]` scripts the replies."""

    def __init__(self, responder=None):
        self.responder = responder or (lambda _f: [])
        self.opened = False
        self.listen = None
        self.tx: list[CanFrame] = []
        self._out = bytearray()
        self._in = bytearray()

    def write(self, data: bytes) -> int:
        self._in.extend(data)
        while True:
            nl = self._in.find(b"\r")
            if nl < 0:
                break
            line = bytes(self._in[:nl])
            del self._in[:nl + 1]
            self._handle(line)
        return len(data)

    def _handle(self, line: bytes) -> None:
        kind = line[:1]
        if kind in (b"O", b"L"):
            self.opened = True
            self.listen = kind == b"L"
        elif kind == b"C":
            self.opened = False
        elif kind in (b"t", b"T"):
            frame = parse_line(line)
            if frame is not None:
                self.tx.append(frame)
                for resp in self.responder(frame):
                    self._out.extend(encode_frame(resp))

    def read(self, n: int) -> bytes:
        take = bytes(self._out[:n])
        del self._out[:n]
        return take

    def reset_input_buffer(self) -> None:
        self._in.clear()

    def close(self) -> None:
        self.opened = False


class FramingTests(unittest.TestCase):
    def test_round_trip(self):
        f = CanFrame(0x7E8, bytes.fromhex("0441057B"))
        self.assertEqual(encode_frame(f), b"t7E84" + b"0441057B" + b"\r")
        back = parse_line(encode_frame(f)[:-1])
        self.assertEqual((back.can_id, back.data), (0x7E8, f.data))

    def test_non_data_lines_ignored(self):
        for line in (b"", b"z", b"V1013", b"\x07", b"R12345678"):
            self.assertIsNone(parse_line(line))

    def test_extended_frame_rejected_on_tx(self):
        with self.assertRaises(ValueError):
            encode_frame(CanFrame(0x18DAF110, b"\x01", extended=True))


class ListenOnlyTests(unittest.TestCase):
    def test_tx_refused_in_listen_only(self):
        bus = SlcanBus(FakeCanable(), listen_only=True)
        bus.open()
        with self.assertRaises(PermissionError):
            bus.send(CanFrame(0x7E0, b"\x02\x10\x03"))

    def test_open_sets_bitrate_and_listen(self):
        dev = FakeCanable()
        SlcanBus(dev, listen_only=True).open()
        self.assertTrue(dev.opened and dev.listen)


class DiagOverSlcanTests(unittest.TestCase):
    def test_single_frame_response(self):
        def responder(tx):
            if tx.can_id == 0x7E0 and tx.data[1:4] == bytes([0x22, 0xF1, 0x90]):
                return [CanFrame(0x7E8, isotp.segment(bytes([0x62, 0xF1, 0x90, 0x12, 0x34]))[0])]
            return []

        bus = SlcanBus(FakeCanable(responder), listen_only=False)
        bus.open()
        r = DiagClient().request(bus, 0x7E0, 0x7E8, bytes([0x22, 0xF1, 0x90]), timeout=1.0)
        self.assertTrue(r.ok)
        self.assertEqual(r.response, bytes([0x62, 0xF1, 0x90, 0x12, 0x34]))

    def test_multiframe_response_sends_flow_control(self):
        payload = bytes([0x62, 0xF1, 0x90]) + bytes(range(20))  # 23 bytes: FF + CFs
        frames = isotp.segment(payload)
        self.assertGreater(len(frames), 1)
        dev = FakeCanable(lambda tx: [CanFrame(0x7E8, f) for f in frames] if tx.can_id == 0x7E0 else [])
        bus = SlcanBus(dev, listen_only=False)
        bus.open()
        r = DiagClient().request(bus, 0x7E0, 0x7E8, bytes([0x22, 0xF1, 0x90]), timeout=1.0)
        self.assertEqual(r.response, payload)
        # the tester must have transmitted a flow-control frame (TX path over slcan)
        self.assertTrue(any(isotp.pci_type(f.data) is isotp.PCI.FLOW_CONTROL for f in dev.tx))


class CliGuardTests(unittest.TestCase):
    def test_uds_without_bench_ack_refused(self):
        from dcxlab.__main__ import main
        self.assertEqual(main(["bench", "/dev/null", "--uds", "7E0", "7E8", "2EF1900102"]), 2)


if __name__ == "__main__":
    unittest.main()
