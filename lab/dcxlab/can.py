"""CAN frame model and log parsers (candump, SavvyCAN/GVRET CSV, DCX JSONL)."""
from __future__ import annotations

import csv
import io
import json
import re
from dataclasses import dataclass


@dataclass(frozen=True)
class CanFrame:
    can_id: int
    data: bytes
    timestamp: float = 0.0  # seconds
    extended: bool = False
    bus: int = 0

    def __post_init__(self) -> None:
        if len(self.data) > 8:
            raise ValueError("classic CAN frames carry at most 8 data bytes")
        limit = 0x1FFFFFFF if self.extended else 0x7FF
        if not 0 <= self.can_id <= limit:
            raise ValueError(f"CAN id 0x{self.can_id:X} out of range")

    @property
    def dlc(self) -> int:
        return len(self.data)

    def to_candump(self, iface: str = "can0") -> str:
        width = 8 if self.extended else 3
        return f"({self.timestamp:.6f}) {iface} {self.can_id:0{width}X}#{self.data.hex().upper()}"


_CANDUMP_RE = re.compile(r"^\((?P<ts>[\d.]+)\)\s+(?P<iface>\S+)\s+(?P<id>[0-9A-Fa-f]+)#(?P<data>[0-9A-Fa-f]*)\s*$")


def parse_candump(text: str) -> list[CanFrame]:
    """Parse `candump -L` log format: `(1609459200.123456) can0 7E8#0441057B`."""
    frames = []
    for lineno, line in enumerate(text.splitlines(), 1):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        m = _CANDUMP_RE.match(line)
        if not m:
            raise ValueError(f"line {lineno}: not candump -L format: {line!r}")
        raw_id = m.group("id")
        iface = m.group("iface")
        bus = int(re.sub(r"\D", "", iface) or 0)
        frames.append(CanFrame(int(raw_id, 16), bytes.fromhex(m.group("data")), float(m.group("ts")),
                               extended=len(raw_id) > 3, bus=bus))
    return frames


def parse_savvycan_csv(text: str) -> list[CanFrame]:
    """Parse SavvyCAN GVRET CSV: Time Stamp,ID,Extended,Bus,LEN,D1..D8 (timestamp in microseconds)."""
    reader = csv.DictReader(io.StringIO(text))
    frames = []
    for row in reader:
        ts = float(row.get("Time Stamp") or row.get("Timestamp") or 0) / 1e6
        cid = int(row["ID"], 16)
        ext = str(row.get("Extended", "false")).strip().lower() in ("true", "1")
        bus = int(row.get("Bus") or 0)
        n = int(row.get("LEN") or row.get("Len") or 0)
        data = bytes(int(row[f"D{i}"], 16) for i in range(1, n + 1))
        frames.append(CanFrame(cid, data, ts, ext, bus))
    return frames


def parse_dcx_jsonl(text: str) -> list[CanFrame]:
    """DCX native export: one JSON object per line {"t":sec,"id":int,"x":bool,"b":bus,"d":"hex"}."""
    frames = []
    for line in text.splitlines():
        if line.strip():
            o = json.loads(line)
            frames.append(CanFrame(o["id"], bytes.fromhex(o["d"]), o["t"], o.get("x", False), o.get("b", 0)))
    return frames


def load_log(path: str) -> list[CanFrame]:
    with open(path, encoding="utf-8") as fh:
        text = fh.read()
    if path.endswith(".csv"):
        return parse_savvycan_csv(text)
    if path.endswith(".jsonl"):
        return parse_dcx_jsonl(text)
    return parse_candump(text)
