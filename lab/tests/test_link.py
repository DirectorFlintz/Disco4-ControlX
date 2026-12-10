import json
import unittest
from pathlib import Path

from dcxlab import link
from dcxlab.link import Frame, LinkError, MsgType

VEC = Path(__file__).resolve().parents[2] / "spec" / "test-vectors" / "dcx_link_v1.json"


class CrcTests(unittest.TestCase):
    def test_check_value(self):
        self.assertEqual(link.crc16_ccitt_false(b"123456789"), 0x29B1)

    def test_empty(self):
        self.assertEqual(link.crc16_ccitt_false(b""), 0xFFFF)


class FrameTests(unittest.TestCase):
    def test_roundtrip(self):
        f = Frame(MsgType.DIAG_REQUEST, 513, 0xDEADBEEF, b"\x22\xf1\x90", 4)
        self.assertEqual(Frame.decode(f.encode()), f)

    def test_header_layout(self):
        raw = Frame(0x10, 0x0102, 0x03040506, b"\x01").encode()
        self.assertEqual(raw[:14].hex(), "dc011000020106050403" + "0001" + "0100")
        self.assertEqual(len(raw), 17)

    def test_rejects_corruption(self):
        raw = bytearray(Frame(0x01, 1, 2, b"abc").encode())
        for i in range(len(raw)):
            bad = bytearray(raw)
            bad[i] ^= 0x40
            with self.assertRaises(LinkError):
                Frame.decode(bytes(bad))

    def test_rejects_short_and_truncated(self):
        with self.assertRaises(LinkError):
            Frame.decode(b"\xdc\x01")
        raw = Frame(0x01, 1, 2, b"abcdef").encode()
        with self.assertRaises(LinkError):
            Frame.decode(raw[:-1])


class FragmentationTests(unittest.TestCase):
    def test_fragment_and_reassemble(self):
        payload = bytes(range(256)) * 3
        frags = link.fragment(MsgType.LOG_CHUNK, 9, 77, payload, 50)
        self.assertEqual(len(frags), 16)
        r = link.Reassembler()
        out = [r.feed(f) for f in frags]
        self.assertTrue(all(o is None for o in out[:-1]))
        self.assertEqual(out[-1].payload, payload)
        self.assertEqual(out[-1].type, MsgType.LOG_CHUNK)

    def test_mtu_23_works(self):
        mp = link.max_payload_for_mtu(23)
        self.assertEqual(mp, 4)
        frags = link.fragment(MsgType.HELLO, 1, 0, link.encode_hello(bytes(16)), mp)
        self.assertTrue(all(len(f) <= 20 for f in frags))
        r = link.Reassembler()
        msgs = [m for m in (r.feed(f) for f in frags) if m]
        self.assertEqual(len(msgs), 1)

    def test_out_of_order_rejected(self):
        frags = link.fragment(MsgType.LOG_CHUNK, 9, 77, bytes(100), 30)
        r = link.Reassembler()
        r.feed(frags[0])
        with self.assertRaises(LinkError):
            r.feed(frags[2])

    def test_overflow(self):
        r = link.Reassembler(max_len=100)
        frags = link.fragment(MsgType.LOG_CHUNK, 1, 0, bytes(300), 60)
        with self.assertRaises(LinkError) as ctx:
            for f in frags:
                r.feed(f)
        self.assertEqual(ctx.exception.code, link.ErrorCode.REASSEMBLY_OVERFLOW)

    def test_stream_decoder_resync(self):
        a = Frame(1, 1, 0, b"x").encode()
        b = Frame(2, 2, 0, b"yz").encode()
        dec = link.StreamDecoder()
        stream = b"\x00\x13garbage" + a + b
        out = []
        for i in range(0, len(stream), 3):
            out += dec.feed(stream[i : i + 3])
        self.assertEqual(out, [a, b])


class PayloadTests(unittest.TestCase):
    def test_hello_ack(self):
        ack = link.HelloAck(1, 0x2F, bytes(range(16)), 1, "fw 1.0")
        self.assertEqual(link.HelloAck.decode(ack.encode()), ack)

    def test_status_size(self):
        s = link.Status(12600, 1, 1, 10, 2, 0, 0, 5, -10, 100, 3)
        self.assertEqual(len(s.encode()), 26)
        self.assertEqual(link.Status.decode(s.encode()), s)

    def test_can_frames(self):
        recs = [link.CanRecord(5, 0x123, False, 0, b"\x01\x02"), link.CanRecord(6, 0x18DAF110, True, 1, b"")]
        self.assertEqual(link.decode_can_frames(link.encode_can_frames(recs)), recs)

    def test_auth_mac_depends_on_all_inputs(self):
        psk, cn, gn = bytes(32), bytes(16), bytes(range(16))
        base = link.auth_mac(psk, cn, gn)
        self.assertEqual(len(base), 16)
        self.assertNotEqual(base, link.auth_mac(b"\x01" + psk[1:], cn, gn))
        self.assertNotEqual(base, link.auth_mac(psk, b"\x01" + cn[1:], gn))


@unittest.skipUnless(VEC.exists(), "run `python -m dcxlab vectors` first")
class VectorTests(unittest.TestCase):
    def test_vectors_match_implementation(self):
        v = json.loads(VEC.read_text())
        for c in v["crc16"]:
            self.assertEqual(link.crc16_ccitt_false(bytes.fromhex(c["input"])), c["crc"])
        for f in v["frames"]:
            fr = Frame(f["type"], f["seq"], f["timestamp_ms"], bytes.fromhex(f["payload"]), f["flags"])
            self.assertEqual(fr.encode().hex(), f["encoded"])
        for fv in v["fragmentation"]:
            got = link.fragment(fv["type"], fv["seq"], fv["timestamp_ms"], bytes.fromhex(fv["payload"]), fv["max_payload"])
            self.assertEqual([g.hex() for g in got], fv["fragments"])


if __name__ == "__main__":
    unittest.main()
