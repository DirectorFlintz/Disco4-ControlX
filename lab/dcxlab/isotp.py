"""ISO 15765-2 (ISO-TP) segmentation and reassembly for classic CAN (8-byte frames)."""
from __future__ import annotations

from dataclasses import dataclass, field
from enum import Enum

PAD_BYTE = 0xAA
MAX_PAYLOAD = 4095


class PCI(Enum):
    SINGLE = 0x0
    FIRST = 0x1
    CONSECUTIVE = 0x2
    FLOW_CONTROL = 0x3


class IsoTpError(Exception):
    pass


def _pad(data: bytes, pad: int | None) -> bytes:
    return data if pad is None else data + bytes([pad]) * (8 - len(data))


def segment(payload: bytes, pad: int | None = PAD_BYTE) -> list[bytes]:
    """Split a diagnostic payload into ISO-TP CAN frames (without flow control timing)."""
    n = len(payload)
    if n == 0:
        raise IsoTpError("empty payload")
    if n > MAX_PAYLOAD:
        raise IsoTpError("payload exceeds 4095 bytes")
    if n <= 7:
        return [_pad(bytes([n]) + payload, pad)]
    frames = [bytes([0x10 | (n >> 8), n & 0xFF]) + payload[:6]]
    sn = 1
    for i in range(6, n, 7):
        frames.append(_pad(bytes([0x20 | sn]) + payload[i : i + 7], pad))
        sn = (sn + 1) & 0x0F
    return frames


def flow_control(block_size: int = 0, st_min: int = 0, status: int = 0, pad: int | None = PAD_BYTE) -> bytes:
    """Flow control frame. status 0 = ContinueToSend, 1 = Wait, 2 = Overflow."""
    return _pad(bytes([0x30 | (status & 0x0F), block_size & 0xFF, st_min & 0xFF]), pad)


def pci_type(frame: bytes) -> PCI:
    if not frame:
        raise IsoTpError("empty frame")
    try:
        return PCI(frame[0] >> 4)
    except ValueError as exc:
        raise IsoTpError(f"invalid PCI nibble 0x{frame[0] >> 4:X}") from exc


@dataclass
class Reassembler:
    """Receives ISO-TP frames. feed() returns a complete payload, 'FC' if a flow control
    frame must be sent, or None while waiting for more consecutive frames."""

    expected: int = 0
    buffer: bytearray = field(default_factory=bytearray)
    next_sn: int = 1
    active: bool = False

    def reset(self) -> None:
        self.expected = 0
        self.buffer = bytearray()
        self.next_sn = 1
        self.active = False

    def feed(self, frame: bytes) -> bytes | str | None:
        kind = pci_type(frame)
        if kind is PCI.SINGLE:
            n = frame[0] & 0x0F
            if n == 0 or n > 7 or n > len(frame) - 1:
                self.reset()
                raise IsoTpError("bad single frame length")
            self.reset()
            return bytes(frame[1 : 1 + n])
        if kind is PCI.FIRST:
            if len(frame) < 8:
                raise IsoTpError("first frame must be 8 bytes")
            n = ((frame[0] & 0x0F) << 8) | frame[1]
            if n < 8:
                self.reset()
                raise IsoTpError("first frame length < 8")
            self.reset()
            self.expected = n
            self.buffer.extend(frame[2:8])
            self.active = True
            return "FC"
        if kind is PCI.CONSECUTIVE:
            if not self.active:
                raise IsoTpError("unexpected consecutive frame")
            sn = frame[0] & 0x0F
            if sn != self.next_sn:
                self.reset()
                raise IsoTpError(f"sequence error: got {sn}, expected {self.next_sn}")
            self.next_sn = (self.next_sn + 1) & 0x0F
            remaining = self.expected - len(self.buffer)
            self.buffer.extend(frame[1 : 1 + min(7, remaining)])
            if len(self.buffer) >= self.expected:
                out = bytes(self.buffer[: self.expected])
                self.reset()
                return out
            return None
        # flow control frames are handled by the sender side
        return None
