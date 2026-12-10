"""Passive CAN log analysis: statistics, counters, checksums, signal correlation, state diffs.

Everything this module produces about unknown traffic is a HYPOTHESIS. It must be confirmed by
repeatable experiments before it may be presented as a verified signal.
"""
from __future__ import annotations

import math
from bisect import bisect_left
from collections import Counter, defaultdict
from dataclasses import dataclass

from .can import CanFrame


@dataclass(frozen=True)
class IdStats:
    can_id: int
    count: int
    period_ms: float | None
    jitter_ms: float | None
    dlcs: tuple[int, ...]
    first_ts: float
    last_ts: float


def id_stats(frames: list[CanFrame]) -> list[IdStats]:
    by_id: dict[int, list[CanFrame]] = defaultdict(list)
    for f in frames:
        by_id[f.can_id].append(f)
    out = []
    for cid, fs in sorted(by_id.items()):
        ts = [f.timestamp for f in fs]
        gaps = [(b - a) * 1000 for a, b in zip(ts, ts[1:])]
        period = sum(gaps) / len(gaps) if gaps else None
        jitter = math.sqrt(sum((g - period) ** 2 for g in gaps) / len(gaps)) if gaps else None
        out.append(IdStats(cid, len(fs), period, jitter, tuple(sorted({f.dlc for f in fs})), ts[0], ts[-1]))
    return out


def bus_load_pct(frames: list[CanFrame], bitrate: int = 500_000) -> float:
    if len(frames) < 2:
        return 0.0
    duration = frames[-1].timestamp - frames[0].timestamp
    bits = sum((47 + 8 * f.dlc) * 1.2 for f in frames)
    return 100.0 * bits / (bitrate * duration) if duration > 0 else 0.0


@dataclass(frozen=True)
class ByteActivity:
    index: int
    distinct: int
    change_rate: float
    entropy_bits: float


def byte_activity(frames: list[CanFrame], can_id: int) -> list[ByteActivity]:
    fs = [f for f in frames if f.can_id == can_id]
    if not fs:
        return []
    width = max(f.dlc for f in fs)
    out = []
    for i in range(width):
        vals = [f.data[i] for f in fs if f.dlc > i]
        changes = sum(1 for a, b in zip(vals, vals[1:]) if a != b)
        counts = Counter(vals)
        n = len(vals)
        entropy = -sum(c / n * math.log2(c / n) for c in counts.values())
        out.append(ByteActivity(i, len(counts), changes / max(1, n - 1), entropy))
    return out


@dataclass(frozen=True)
class Hypothesis:
    can_id: int
    kind: str
    location: str
    confidence: float
    detail: str
    verification: str = "hypothesis"


def detect_counters(frames: list[CanFrame], can_id: int, min_frames: int = 20) -> list[Hypothesis]:
    fs = [f for f in frames if f.can_id == can_id]
    if len(fs) < min_frames:
        return []
    out = []
    width = min(f.dlc for f in fs)
    for i in range(width):
        for name, mask, shift, mod in (("byte", 0xFF, 0, 256), ("lo-nibble", 0x0F, 0, 16), ("hi-nibble", 0xF0, 4, 16)):
            vals = [(f.data[i] & mask) >> shift for f in fs]
            if len(set(vals)) < min(mod, 4):
                continue
            hits = sum(1 for a, b in zip(vals, vals[1:]) if (a + 1) % mod == b)
            ratio = hits / (len(vals) - 1)
            if ratio > 0.95:
                out.append(Hypothesis(can_id, "rolling_counter", f"byte {i} {name}", round(ratio, 3),
                                      f"increments by 1 mod {mod} in {ratio:.1%} of frames"))
    return out


def detect_xor_checksum(frames: list[CanFrame], can_id: int) -> list[Hypothesis]:
    """Check whether a nibble/byte equals the XOR of the other payload bytes (a few common variants)."""
    fs = [f for f in frames if f.can_id == can_id and f.dlc >= 2]
    if len(fs) < 10:
        return []
    out = []
    n = fs[0].dlc
    for pos in range(n):
        for name, extract in (("byte", lambda b: b), ("hi-nibble", lambda b: b >> 4), ("lo-nibble", lambda b: b & 0x0F)):
            ok = 0
            for f in fs:
                x = 0
                for j, b in enumerate(f.data):
                    if j != pos:
                        x ^= b
                if name == "byte":
                    ok += extract(f.data[pos]) == x
                else:
                    ok += extract(f.data[pos]) == (x & 0x0F)
            ratio = ok / len(fs)
            if ratio > 0.98 and name != "byte":
                out.append(Hypothesis(can_id, "xor_checksum", f"byte {pos} {name}", round(ratio, 3),
                                      "equals low nibble of XOR of the other bytes"))
            elif ratio > 0.98:
                out.append(Hypothesis(can_id, "xor_checksum", f"byte {pos}", round(ratio, 3), "XOR of other bytes"))
    return out


def _pearson(xs: list[float], ys: list[float]) -> float:
    n = len(xs)
    if n < 3:
        return 0.0
    mx, my = sum(xs) / n, sum(ys) / n
    sxx = sum((x - mx) ** 2 for x in xs)
    syy = sum((y - my) ** 2 for y in ys)
    if sxx == 0 or syy == 0:
        return 0.0
    return sum((x - mx) * (y - my) for x, y in zip(xs, ys)) / math.sqrt(sxx * syy)


def _linfit(xs: list[float], ys: list[float]) -> tuple[float, float]:
    n = len(xs)
    mx, my = sum(xs) / n, sum(ys) / n
    sxx = sum((x - mx) ** 2 for x in xs)
    if sxx == 0:
        return 0.0, my
    slope = sum((x - mx) * (y - my) for x, y in zip(xs, ys)) / sxx
    return slope, my - slope * mx


def _interp(ref: list[tuple[float, float]], t: float) -> float | None:
    times = [r[0] for r in ref]
    i = bisect_left(times, t)
    if i == 0 or i >= len(ref):
        return None
    (t0, v0), (t1, v1) = ref[i - 1], ref[i]
    return v0 + (v1 - v0) * (t - t0) / (t1 - t0) if t1 != t0 else v0


@dataclass(frozen=True)
class SignalCandidate:
    can_id: int
    start_byte: int
    length: int
    endian: str
    correlation: float
    scale: float
    offset: float
    verification: str = "hypothesis"


def correlate_signal(frames: list[CanFrame], can_id: int, reference: list[tuple[float, float]],
                     top: int = 5) -> list[SignalCandidate]:
    """Find byte fields of `can_id` that track a reference time series (e.g. OBD PID 0C rpm).

    Reference values are interpolated at each frame's timestamp. Candidates: every 8-bit byte and
    every 16-bit big/little-endian pair. Returns the best fields by |r| with a linear fit.
    """
    fs = [f for f in frames if f.can_id == can_id]
    pairs = [(f, _interp(reference, f.timestamp)) for f in fs]
    pairs = [(f, v) for f, v in pairs if v is not None]
    if len(pairs) < 10:
        return []
    width = min(f.dlc for f, _ in pairs)
    ys = [v for _, v in pairs]
    cands = []
    for i in range(width):
        fields = [(1, "u8", lambda d, i=i: d[i])]
        if i + 1 < width:
            fields.append((2, "be", lambda d, i=i: (d[i] << 8) | d[i + 1]))
            fields.append((2, "le", lambda d, i=i: d[i] | (d[i + 1] << 8)))
        for length, endian, get in fields:
            xs = [float(get(f.data)) for f, _ in pairs]
            r = _pearson(xs, ys)
            if abs(r) > 0.5:
                scale, offset = _linfit(xs, ys)
                cands.append(SignalCandidate(can_id, i, length, endian, round(r, 4), scale, offset))
    cands.sort(key=lambda c: (-abs(c.correlation), c.length))
    return cands[:top]


@dataclass(frozen=True)
class StateDiff:
    can_id: int
    byte: int
    bit: int
    value_a: int
    value_b: int


def diff_states(frames_a: list[CanFrame], frames_b: list[CanFrame]) -> list[StateDiff]:
    """Bits that are constant within each capture but differ between them (e.g. door closed vs open)."""

    def constant_bits(frames):
        by_id = defaultdict(list)
        for f in frames:
            by_id[f.can_id].append(f.data)
        out = {}
        for cid, datas in by_id.items():
            width = min(len(d) for d in datas)
            for b in range(width):
                for bit in range(8):
                    vals = {(d[b] >> bit) & 1 for d in datas}
                    if len(vals) == 1:
                        out[(cid, b, bit)] = vals.pop()
        return out

    a, b = constant_bits(frames_a), constant_bits(frames_b)
    return [StateDiff(k[0], k[1], k[2], a[k], b[k]) for k in sorted(a.keys() & b.keys()) if a[k] != b[k]]
