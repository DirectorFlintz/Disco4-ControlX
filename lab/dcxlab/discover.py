"""Find which CAN bits react to something the owner does (press a switch, open a door).

Method: the owner marks the moment of each action. For every (CAN ID, byte, bit) we count how many
markers are followed by a change within a short window, and how often the bit changes elsewhere.
Bits that change at (almost) every marker and rarely otherwise are good candidates.
Every result is a HYPOTHESIS until a repeated experiment confirms it.
"""
from __future__ import annotations

from bisect import bisect_left, bisect_right
from collections import defaultdict
from dataclasses import dataclass

from .can import CanFrame


@dataclass(frozen=True)
class Candidate:
    can_id: int
    byte: int
    bit: int
    marker_hits: int
    markers: int
    background_changes: int
    score: float
    before: int
    after: int

    def describe(self) -> str:
        return (f"0x{self.can_id:03X} byte {self.byte} bit {self.bit}: endret ved {self.marker_hits}/{self.markers} "
                f"markører, {self.background_changes} andre endringer, {self.before}->{self.after} "
                f"(score {self.score:.2f}, hypotese)")


def bit_changes(frames: list[CanFrame]) -> dict[tuple[int, int, int], list[tuple[float, int, int]]]:
    """(can_id, byte, bit) -> [(time, old, new)] for every bit flip, per CAN ID in time order."""
    last: dict[int, bytes] = {}
    out: dict[tuple[int, int, int], list[tuple[float, int, int]]] = defaultdict(list)
    for f in sorted(frames, key=lambda fr: fr.timestamp):
        prev = last.get(f.can_id)
        last[f.can_id] = f.data
        if prev is None:
            continue
        for i in range(min(len(prev), len(f.data))):
            diff = prev[i] ^ f.data[i]
            while diff:
                bit = (diff & -diff).bit_length() - 1
                out[(f.can_id, i, bit)].append((f.timestamp, (prev[i] >> bit) & 1, (f.data[i] >> bit) & 1))
                diff &= diff - 1
    return out


def find_candidates(frames: list[CanFrame], markers: list[float], window_s: float = 1.0,
                    max_background_per_min: float = 6.0, limit: int = 20) -> list[Candidate]:
    if not markers:
        return []
    markers = sorted(markers)
    duration_min = max((frames[-1].timestamp - frames[0].timestamp) / 60, 1 / 60) if frames else 1.0
    out = []
    for (cid, byte, bit), changes in bit_changes(frames).items():
        times = [t for t, _o, _n in changes]
        hits = 0
        near = set()
        for m in markers:
            lo, hi = bisect_left(times, m - 0.2), bisect_right(times, m + window_s)
            if hi > lo:
                hits += 1
                near.update(range(lo, hi))
        if hits == 0:
            continue
        background = len(changes) - len(near)
        if background / duration_min > max_background_per_min:
            continue  # counters, sensor noise, fast-moving values
        score = hits / len(markers) * (1 / (1 + background))
        first = changes[min(near)]
        out.append(Candidate(cid, byte, bit, hits, len(markers), background, score, first[1], first[2]))
    out.sort(key=lambda c: (-c.score, c.can_id, c.byte, c.bit))
    return out[:limit]
