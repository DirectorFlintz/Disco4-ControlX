"""Tester-side ISO-TP diagnostic client running on the virtual bus."""
from __future__ import annotations

from dataclasses import dataclass, field

from . import isotp
from .can import CanFrame


@dataclass
class DiagResult:
    ok: bool
    response: bytes | None
    rx_id: int | None
    error: str | None = None


@dataclass
class DiagClient:
    name: str = "tester"
    pad: int = isotp.PAD_BYTE
    _rx_ids: set = field(default_factory=set)
    _reasm: dict = field(default_factory=dict)
    _done: list = field(default_factory=list)
    _pending_cf: list = field(default_factory=list)
    _tx_id: int = 0
    _fc_target: dict = field(default_factory=dict)

    def on_frame(self, frame: CanFrame, bus) -> None:
        if frame.can_id not in self._rx_ids:
            return
        try:
            kind = isotp.pci_type(frame.data)
            if kind is isotp.PCI.FLOW_CONTROL:
                for f in self._pending_cf:
                    bus.send(CanFrame(self._tx_id, f), self)  # ISO-TP: no multi-frame requests on functional ID
                self._pending_cf = []
                return
            r = self._reasm.setdefault(frame.can_id, isotp.Reassembler())
            result = r.feed(frame.data)
        except isotp.IsoTpError as exc:
            self._done.append((frame.can_id, None, str(exc)))
            return
        if result == "FC":
            target = frame.can_id - 8 if self._tx_id == 0x7DF else self._tx_id
            bus.send(CanFrame(target, isotp.flow_control(pad=self.pad)), self)
        elif isinstance(result, bytes):
            self._done.append((frame.can_id, result, None))

    def tick(self, now, bus) -> None:
        pass

    def request(self, bus, tx_id: int, rx_ids, payload: bytes, timeout: float = 0.5,
                collect_all: bool = False) -> list[DiagResult] | DiagResult:
        """Send a request and step the bus until a final response (handles NRC 0x78)."""
        if self not in bus.nodes:
            bus.attach(self)
        self._tx_id = tx_id
        self._rx_ids = set([rx_ids] if isinstance(rx_ids, int) else rx_ids)
        self._reasm = {}
        self._done = []
        frames = isotp.segment(payload, self.pad)
        self._pending_cf = frames[1:]
        bus.send(CanFrame(tx_id, frames[0]), self)
        deadline = bus.now + timeout
        results: list[DiagResult] = []
        while bus.now < deadline:
            bus.advance(0.001)
            while self._done:
                rx, resp, err = self._done.pop(0)
                if resp is not None and len(resp) >= 3 and resp[0] == 0x7F and resp[2] == 0x78:
                    deadline = bus.now + 5.0  # response pending: extend (P2* timing)
                    continue
                results.append(DiagResult(resp is not None, resp, rx, err))
                if not collect_all:
                    return results[0]
        if collect_all:
            return results
        return DiagResult(False, None, None, "timeout")
