"""Anomaly detection on logged signals. Every result is a HYPOTHESIS for a human to check.

Three detectors, all explainable:
  * range:    value outside the documented physical range of a standard OBD PID (data/obd_pids.json)
  * spike:    robust z-score against a rolling median / MAD window
  * flatline: a signal that should vary stays bit-identical for a long run (stuck sensor or stale data)
"""
from __future__ import annotations

import json
from dataclasses import dataclass
from functools import lru_cache
from statistics import median

from .kb import DATA_DIR


@dataclass(frozen=True)
class Anomaly:
    signal: str
    kind: str  # "range" | "spike" | "flatline"
    t: float
    value: float
    score: float
    explanation: str
    verification: str = "hypothesis"


@lru_cache(maxsize=1)
def pid_ranges() -> dict[str, tuple[float, float, str]]:
    """Physical range per standard PID, keyed 'pid:0C'. From SAE J1979 scaling, not vehicle limits."""
    doc = json.loads((DATA_DIR / "obd_pids.json").read_text(encoding="utf-8"))
    out = {}
    for p in doc.get("pids", []):
        if p.get("min") is not None and p.get("max") is not None:
            out[f"pid:{p['pid'].upper()}"] = (float(p["min"]), float(p["max"]), p["name_no"])
    return out


def range_check(signal: str, samples: list[tuple[float, float]]) -> list[Anomaly]:
    limits = pid_ranges().get(signal.upper().replace("PID:", "pid:"))
    if not limits:
        return []
    lo, hi, name = limits
    return [
        Anomaly(signal, "range", t, v, abs(v - (hi if v > hi else lo)),
                f"{name}: {v:g} er utenfor standardens område {lo:g}–{hi:g}. Tyder på dekodingsfeil eller feil PID.")
        for t, v in samples if v < lo or v > hi
    ]


def spikes(signal: str, samples: list[tuple[float, float]], window: int = 30, threshold: float = 6.0) -> list[Anomaly]:
    """Robust z = 0.6745 * |x - median| / MAD over the preceding window."""
    out = []
    values = [v for _, v in samples]
    for i in range(window, len(samples)):
        ref = values[i - window:i]
        med = median(ref)
        mad = median(abs(x - med) for x in ref)
        if mad == 0:
            continue
        z = 0.6745 * abs(values[i] - med) / mad
        if z >= threshold:
            t, v = samples[i]
            out.append(Anomaly(signal, "spike", t, v, z,
                               f"Brå endring: {v:g} mot median {med:g} i forrige vindu (robust z = {z:.1f})."))
    return out


def flatlines(signal: str, samples: list[tuple[float, float]], min_run: int = 60,
              expect_variation: bool = True) -> list[Anomaly]:
    if not expect_variation or len(samples) < min_run:
        return []
    out = []
    run_start = 0
    for i in range(1, len(samples) + 1):
        if i == len(samples) or samples[i][1] != samples[run_start][1]:
            length = i - run_start
            if length >= min_run:
                t, v = samples[run_start]
                out.append(Anomaly(signal, "flatline", t, v, float(length),
                                   f"Uendret verdi {v:g} i {length} målinger. Mulig fastlåst sensor eller gamle data."))
            run_start = i
    return out


# Signals that vary while the engine runs. Coolant and battery may legitimately sit still.
VARYING_SIGNALS = {"pid:0C", "pid:0D", "pid:04", "pid:0B", "pid:10", "pid:5E"}


def analyze(series: dict[str, list[tuple[float, float]]]) -> list[Anomaly]:
    """series maps a signal name ('pid:0C', 'battery_v', ...) to (time_s, value) samples."""
    found: list[Anomaly] = []
    for signal, samples in series.items():
        samples = sorted(samples)
        found += range_check(signal, samples)
        found += spikes(signal, samples)
        found += flatlines(signal, samples, expect_variation=signal.upper().replace("PID:", "pid:") in VARYING_SIGNALS)
    return sorted(found, key=lambda a: (a.t, a.signal))
