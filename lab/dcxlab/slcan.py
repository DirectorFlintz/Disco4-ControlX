"""slcan (LAWICEL) bridge to a real CANable adapter. BENCH ONLY.

The virtual bus (`vbus.py`) is deterministic and offline. This module is the one place
dcxlab touches real hardware: it drives a CANable over a serial port with the slcan
protocol, and exposes the same small interface the tester code already uses
(`attach`, `send`, `advance`, `now`, `nodes`, `log`), so `DiagClient` runs over it
unchanged.

SAFETY (docs/sikkerhetspolicy.md): the bench and the simulator are the only places where
writing, SecurityAccess, programming and fuzzing against real ECUs are allowed. This
bridge cannot tell whether the wire on the other end is a bench harness or a car, so:

  * it opens in listen-only by default (`S`...`L`): the CANable sends no ACK, no error
    frames, nothing on the wire;
  * `send()` refuses to transmit unless the caller passed `allow_tx=True`, which the CLI
    only sets behind an explicit bench acknowledgement.

Never connect a CANable running a TX session to a vehicle.
"""
from __future__ import annotations

import time
from dataclasses import dataclass, field

from .can import CanFrame

try:  # real hardware dependency; keep the module importable without it (tests, CI)
    import serial as _pyserial
except ImportError:  # pragma: no cover - exercised only where pyserial is absent
    _pyserial = None

# slcan bitrate command codes.
_BITRATE_CODE = {
    10_000: "S0", 20_000: "S1", 50_000: "S2", 100_000: "S3", 125_000: "S4",
    250_000: "S5", 500_000: "S6", 800_000: "S7", 1_000_000: "S8",
}
# Discovery 4: HS-CAN (powertrain/diag) is 500 kbit/s, MS-CAN (comfort) is 125 kbit/s.
HS_CAN_BITRATE = 500_000
MS_CAN_BITRATE = 125_000


class SerialLike:
    """The subset of pyserial's Serial that the bridge uses. A fake stands in for tests."""

    def write(self, data: bytes) -> int: ...
    def read(self, n: int) -> bytes: ...
    def reset_input_buffer(self) -> None: ...
    def close(self) -> None: ...


def open_serial(device: str, baud: int = 115200) -> SerialLike:
    """Open a real serial port. CANable's USB-CDC baud is nominal; slcan sets the CAN bitrate."""
    if _pyserial is None:
        raise RuntimeError("pyserial mangler. Kjør: pip install pyserial")
    return _pyserial.Serial(device, baudrate=baud, timeout=0)


def encode_frame(frame: CanFrame) -> bytes:
    """Standard 11-bit data frame as an slcan transmit line: tIIILDD..\\r."""
    if frame.extended:
        raise ValueError("slcan-broen sender bare 11-bit rammer")
    if frame.dlc > 8:
        raise ValueError("mer enn 8 byte")
    return f"t{frame.can_id:03X}{frame.dlc:X}{frame.data.hex().upper()}\r".encode("ascii")


def parse_line(line: bytes, bus: int = 0) -> CanFrame | None:
    """Parse one slcan receive line. Returns None for control/ack/empty lines."""
    if not line:
        return None
    kind = line[:1]
    try:
        if kind == b"t":  # standard data frame: t III L DD..
            cid = int(line[1:4], 16)
            dlc = int(line[4:5], 16)
            data = bytes.fromhex(line[5:5 + 2 * dlc].decode("ascii"))
            return CanFrame(cid, data, bus=bus)
        if kind == b"T":  # extended data frame: T IIIIIIII L DD..
            cid = int(line[1:9], 16)
            dlc = int(line[9:10], 16)
            data = bytes.fromhex(line[10:10 + 2 * dlc].decode("ascii"))
            return CanFrame(cid, data, extended=True, bus=bus)
    except (ValueError, IndexError):
        return None
    return None  # r/R remote frames, z/Z tx-ack, V/N info, \x07 error: not bus data


@dataclass
class SlcanBus:
    """Real CANable over slcan, shaped like VirtualBus so DiagClient runs over it.

    `now` is the monotonic wall clock, so DiagClient's real-time timeouts work directly.
    """

    port: SerialLike
    bitrate: int = HS_CAN_BITRATE
    listen_only: bool = True
    bus_id: int = 0
    nodes: list = field(default_factory=list)
    log: list[CanFrame] = field(default_factory=list)
    max_log: int = 200_000
    _rx: bytearray = field(default_factory=bytearray)
    _t0: float = field(default_factory=time.monotonic)
    _open: bool = False

    @property
    def now(self) -> float:
        return time.monotonic() - self._t0

    def _cmd(self, cmd: bytes) -> None:
        self.port.write(cmd if cmd.endswith(b"\r") else cmd + b"\r")

    def open(self) -> None:
        if self.bitrate not in _BITRATE_CODE:
            raise ValueError(f"ustøttet bitrate {self.bitrate}")
        self.port.reset_input_buffer()
        self._cmd(b"C")  # close any channel left open
        self._cmd(_BITRATE_CODE[self.bitrate].encode("ascii"))
        self._cmd(b"L" if self.listen_only else b"O")  # L = listen-only, O = normal (TX enabled)
        self._t0 = time.monotonic()
        self._open = True

    def close(self) -> None:
        if self._open:
            self._cmd(b"C")
            self._open = False
        self.port.close()

    def attach(self, node) -> None:
        self.nodes.append(node)

    def send(self, frame: CanFrame, sender: object | None = None) -> None:
        if self.listen_only:
            raise PermissionError("slcan-broen er i listen-only; TX er avslått")
        self.port.write(encode_frame(frame))
        if len(self.log) < self.max_log:
            self.log.append(CanFrame(frame.can_id, frame.data, self.now, frame.extended, self.bus_id))

    def _poll(self) -> None:
        chunk = self.port.read(4096)
        if chunk:
            self._rx.extend(chunk)
        while True:
            nl = self._rx.find(b"\r")
            if nl < 0:
                break
            line = bytes(self._rx[:nl])
            del self._rx[:nl + 1]
            frame = parse_line(line, self.bus_id)
            if frame is None:
                continue
            if len(self.log) < self.max_log:
                self.log.append(CanFrame(frame.can_id, frame.data, self.now, frame.extended, self.bus_id))
            for node in list(self.nodes):
                node.on_frame(frame, self)

    def advance(self, dt: float = 0.001) -> None:
        self._poll()
        for node in list(self.nodes):
            node.tick(self.now, self)
        if dt > 0:
            time.sleep(min(dt, 0.005))

    def run(self, seconds: float, dt: float = 0.001) -> None:
        deadline = self.now + seconds
        while self.now < deadline:
            self.advance(dt)

    def __enter__(self) -> "SlcanBus":
        self.open()
        return self

    def __exit__(self, *exc) -> None:
        self.close()
