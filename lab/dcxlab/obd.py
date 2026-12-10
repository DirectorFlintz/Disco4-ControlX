"""SAE J1979 / ISO 15031-5 OBD-II decoding (standard data only)."""
from __future__ import annotations

import json
from dataclasses import dataclass
from functools import lru_cache
from pathlib import Path

DATA_DIR = Path(__file__).resolve().parents[2] / "data"

DTC_LETTERS = "PCBU"

OBD_STANDARDS = {
    1: "OBD-II (CARB)", 2: "OBD (EPA)", 3: "OBD og OBD-II", 4: "OBD-I", 5: "Ikke OBD-kompatibel",
    6: "EOBD (Europa)", 7: "EOBD og OBD-II", 8: "EOBD og OBD", 9: "EOBD, OBD og OBD-II",
    10: "JOBD", 13: "JOBD, EOBD og OBD-II", 17: "EMD", 33: "HD EOBD-I", 34: "HD EOBD-I N",
}


@dataclass(frozen=True)
class PidDef:
    pid: int
    name: str
    name_no: str
    unit: str
    nbytes: int
    mul: float
    div: float
    offset: float

    def decode(self, data: bytes) -> float:
        if len(data) < self.nbytes:
            raise ValueError(f"PID {self.pid:02X}: need {self.nbytes} bytes, got {len(data)}")
        raw = int.from_bytes(data[: self.nbytes], "big")
        return raw * self.mul / self.div + self.offset

    def encode(self, value: float) -> bytes:
        """Inverse of decode (used by the simulator)."""
        raw = round((value - self.offset) * self.div / self.mul)
        raw = max(0, min(raw, (1 << (8 * self.nbytes)) - 1))
        return raw.to_bytes(self.nbytes, "big")


@lru_cache(maxsize=1)
def pid_catalog() -> dict[int, PidDef]:
    doc = json.loads((DATA_DIR / "obd_pids.json").read_text(encoding="utf-8"))
    out = {}
    for p in doc["pids"]:
        pid = int(p["pid"], 16)
        out[pid] = PidDef(pid, p["name"], p["name_no"], p["unit"], p["bytes"], p["mul"], p["div"], p["offset"])
    return out


def decode_dtc(hi: int, lo: int) -> str:
    """Two-byte J2012 DTC -> 'P0087' style string."""
    letter = DTC_LETTERS[(hi >> 6) & 0x03]
    return f"{letter}{(hi >> 4) & 0x03}{hi & 0x0F:X}{lo:02X}"


def encode_dtc(code: str) -> bytes:
    code = code.strip().upper()
    if len(code) != 5 or code[0] not in DTC_LETTERS:
        raise ValueError(f"invalid DTC {code!r}")
    hi = (DTC_LETTERS.index(code[0]) << 6) | (int(code[1]) << 4) | int(code[2], 16)
    return bytes([hi, int(code[3:], 16)])


def decode_mode03(resp: bytes, expect_sid: int = 0x43) -> list[str]:
    """Decode mode 03/07/0A response on CAN: [sid, count, hi, lo, ...]."""
    if not resp or resp[0] != expect_sid:
        raise ValueError("unexpected response SID")
    count = resp[1]
    body = resp[2:]
    if len(body) < 2 * count:
        raise ValueError("truncated DTC list")
    return [decode_dtc(body[i], body[i + 1]) for i in range(0, 2 * count, 2)]


def decode_supported_pids(base: int, data: bytes) -> list[int]:
    """Decode a 4-byte 'PIDs supported' bitmap for PIDs base+1 .. base+32."""
    bits = int.from_bytes(data[:4], "big")
    return [base + i + 1 for i in range(32) if bits & (1 << (31 - i))]


@dataclass(frozen=True)
class MonitorStatus:
    mil_on: bool
    dtc_count: int
    compression_ignition: bool


def decode_monitor_status(data: bytes) -> MonitorStatus:
    return MonitorStatus(bool(data[0] & 0x80), data[0] & 0x7F, bool(data[1] & 0x08))


def decode_mode01(resp: bytes) -> tuple[int, object]:
    """Decode a positive mode 01 response [0x41, pid, data...]."""
    if len(resp) < 2 or resp[0] != 0x41:
        raise ValueError("not a mode 01 response")
    pid, data = resp[1], resp[2:]
    if pid in (0x00, 0x20, 0x40, 0x60, 0x80, 0xA0, 0xC0):
        return pid, decode_supported_pids(pid, data)
    if pid == 0x01:
        return pid, decode_monitor_status(data)
    if pid == 0x1C:
        return pid, OBD_STANDARDS.get(data[0], f"ukjent ({data[0]})")
    definition = pid_catalog().get(pid)
    if definition is None:
        raise KeyError(f"PID {pid:02X} not in catalog")
    return pid, definition.decode(data)


def decode_vin(resp: bytes) -> str:
    """Mode 09 PID 02 on CAN: [0x49, 0x02, count, 17 ASCII]."""
    if len(resp) < 3 or resp[0] != 0x49 or resp[1] != 0x02:
        raise ValueError("not a VIN response")
    return resp[3:].decode("ascii", errors="replace").strip("\x00 ")
