"""Signal catalog (data/signal_catalog.json): decode broadcast CAN signals per profile.

Profiles:
  * "simulator": synthetic frames from the DCX simulator. Says nothing about the real car.
  * "vehicle":   filled in only after a signal is found on the car and confirmed by an experiment.
"""
from __future__ import annotations

import json
from dataclasses import dataclass
from functools import lru_cache

from .obd import DATA_DIR

PROFILES = ("simulator", "vehicle")


@dataclass(frozen=True)
class Layout:
    bus: str
    can_id: int
    byte: int
    bit: int
    length: int
    byte_order: str
    signed: bool
    scale: float
    offset: float

    @staticmethod
    def from_json(d: dict) -> "Layout":
        return Layout(d["bus"], int(d["can_id"], 16), d["byte"], d.get("bit", 0), d["length"],
                      d.get("byte_order", "big"), d.get("signed", False), d.get("scale", 1), d.get("offset", 0))

    @property
    def nbytes(self) -> int:
        return (self.bit + self.length + 7) // 8

    def raw(self, data: bytes) -> int | None:
        chunk = data[self.byte:self.byte + self.nbytes]
        if len(chunk) < self.nbytes:
            return None
        value = (int.from_bytes(chunk, self.byte_order) >> self.bit) & ((1 << self.length) - 1)
        if self.signed and value >> (self.length - 1):
            value -= 1 << self.length
        return value

    def decode(self, data: bytes) -> float | None:
        raw = self.raw(data)
        return None if raw is None else raw * self.scale + self.offset

    def encode_into(self, data: bytearray, value: float) -> None:
        raw = round((value - self.offset) / self.scale)
        mask = (1 << self.length) - 1
        raw &= mask
        current = int.from_bytes(data[self.byte:self.byte + self.nbytes], self.byte_order)
        current = (current & ~(mask << self.bit)) | (raw << self.bit)
        data[self.byte:self.byte + self.nbytes] = current.to_bytes(self.nbytes, self.byte_order)


@dataclass(frozen=True)
class Signal:
    id: str
    system: str
    name_no: str
    unit: str
    kind: str
    values: dict[str, str] | None
    layouts: dict[str, Layout]
    vehicle_verification: str
    obd_fallback: str | None

    def layout(self, profile: str) -> Layout | None:
        return self.layouts.get(profile)

    def verification(self, profile: str) -> str:
        return "simulated" if profile == "simulator" else self.vehicle_verification

    def label(self, value: float | None) -> str:
        if value is None:
            return "ukjent"
        if self.kind == "enum" and self.values:
            return self.values.get(str(int(value)), f"ukjent ({int(value)})")
        return f"{value:g} {self.unit}".strip()


@lru_cache(maxsize=1)
def catalog() -> dict[str, Signal]:
    doc = json.loads((DATA_DIR / "signal_catalog.json").read_text(encoding="utf-8"))
    out = {}
    for s in doc["signals"]:
        layouts = {p: Layout.from_json(s[p]) for p in PROFILES if s.get(p)}
        out[s["id"]] = Signal(s["id"], s["system"], s["name_no"], s["unit"], s["kind"], s.get("values"), layouts,
                              s.get("vehicle_verification", "unknown"), s.get("obd_fallback"))
    return out


class StatusTracker:
    """Latest decoded value of every catalog signal that has a layout for the given profile."""

    def __init__(self, profile: str = "simulator") -> None:
        if profile not in PROFILES:
            raise ValueError(profile)
        self.profile = profile
        self.values: dict[str, tuple[float, float]] = {}  # id -> (value, timestamp)
        self._by_id: dict[int, list[Signal]] = {}
        for sig in catalog().values():
            lay = sig.layout(profile)
            if lay:
                self._by_id.setdefault(lay.can_id, []).append(sig)

    def feed(self, can_id: int, data: bytes, timestamp: float) -> None:
        for sig in self._by_id.get(can_id, ()):
            value = sig.layouts[self.profile].decode(data)
            if value is not None:
                self.values[sig.id] = (value, timestamp)

    def value(self, signal_id: str) -> float | None:
        v = self.values.get(signal_id)
        return v[0] if v else None

    def state(self, now: float | None = None, max_age: float | None = None) -> dict[str, tuple[float, str]]:
        """id -> (value, verification) for control preconditions.

        With now and max_age, values older than max_age seconds are left out (treated as not measured).
        """
        cat = catalog()
        return {sid: (v, cat[sid].verification(self.profile)) for sid, (v, t) in self.values.items()
                if now is None or max_age is None or now - t <= max_age}
