"""Policy v2: owner-approved control of comfort functions through the car's own switch requests.

A control may be sent only if ALL of these hold:
  1. It is in data/control_catalog.json and not in the refused list.
  2. Method 'driver_request' (a switch message recorded from this car). Other methods are not implemented.
  3. Status is high enough for the target: vehicle needs 'vehicle_verified', bench needs 'bench_verified'
     or better. The simulator accepts any control that has a simulator frame.
  4. The frame is a classic 11-bit data frame outside the diagnostic range 0x700-0x7FF, at most 8 bytes,
     at most 10 repetitions and at least 20 ms apart.
  5. Every precondition is true, judged from signals whose verification is good enough for the target
     (vehicle: 'verified'; bench: 'verified' or 'probable'; simulator: simulated values).
  6. The owner confirmed this action in the app, and the same control was not sent in the last 2 s.
Diagnostic requests (UDS/OBD) are still governed by policy.py and are unchanged by v2.
"""
from __future__ import annotations

import json
from dataclasses import dataclass, field
from functools import lru_cache

from .obd import DATA_DIR
from .policy import Target

STATUS_RANK = {"research": 0, "unrecorded": 0, "recorded": 1, "bench_verified": 2, "vehicle_verified": 3}
SIGNAL_TRUST = {
    Target.VEHICLE: {"verified"},
    Target.BENCH: {"verified", "probable"},
    Target.SIMULATOR: {"simulated", "verified", "probable"},
}
MIN_REPEAT_INTERVAL_S = 2.0
# The gateway judges preconditions only from signals it has seen on the bus within this time.
SIGNAL_MAX_AGE_S = 1.0
SPEED_ZERO_KMH = 0.5
# Precondition -> signal it is judged from, and the test (C: dcx_control.c precondition()).
PRECONDITION_SIGNALS = {
    "speed_zero": "vehicle_speed",
    "gear_park": "gear_position",
    "epb_applied": "epb_state",
    "ignition_on": "ignition_state",
    "engine_running": "engine_rpm",
}
PRECONDITION_TESTS = {
    "speed_zero": lambda v: v <= SPEED_ZERO_KMH,
    "gear_park": lambda v: int(v) == 0,
    "epb_applied": lambda v: int(v) == 1,
    "ignition_on": lambda v: int(v) >= 2,
    "engine_running": lambda v: v > 400,
}
PARK_CONDITIONS = ("speed_zero", "gear_park", "epb_applied")


@dataclass(frozen=True)
class ControlDecision:
    allowed: bool
    reason: str
    failed: tuple[str, ...] = ()


@lru_cache(maxsize=1)
def control_catalog() -> dict:
    return json.loads((DATA_DIR / "control_catalog.json").read_text(encoding="utf-8"))


def controls() -> dict[str, dict]:
    return {c["id"]: c for c in control_catalog()["controls"]}


def refused_ids() -> set[str]:
    return {r["id"] for r in control_catalog()["refused"]}


FRAME_FACTS = (
    ("counter_or_checksum", "ukjent om meldingen har teller eller sjekksum", "meldingen har teller eller sjekksum"),
    ("other_sender", "ukjent om en annen modul sender samme ID", "en annen modul sender samme ID"),
)


def signal_profile(target: Target) -> str:
    """Which signal-catalog layouts the gateway decodes for a target."""
    return "simulator" if target is Target.SIMULATOR else "vehicle"


def control_frame(control_id: str, target: Target) -> dict | None:
    control = controls().get(control_id) or {}
    return control.get("simulator_frame" if target is Target.SIMULATOR else "vehicle_frame")


def result_message(decision: ControlDecision) -> str:
    """Text the gateway returns in CONTROL_RESULT (C: dcx_control_message)."""
    return f"{decision.reason}: {'; '.join(decision.failed)}" if decision.failed else decision.reason


def check_frame(frame: dict | None, real: bool = False) -> str | None:
    """Why a control frame may not be sent, or None.

    For the car and the bench (real=True) the recorded frame must also state that it has no
    counter or checksum, and that no other module sends the same ID. A copied frame with a
    counter is rejected or sets faults, and two senders on one ID cause bit errors and can
    push the real module into bus-off (docs/research/03 section 5).
    """
    if not frame:
        return "ingen melding tatt opp"
    can_id = int(frame["can_id"], 16)
    data = bytes.fromhex(frame["data"])
    if can_id > 0x7FF:
        return "bare 11-bit ID"
    if 0x700 <= can_id <= 0x7FF:
        return "diagnose-ID-er (0x700-0x7FF) kan ikke sendes som styring"
    if len(data) > 8:
        return "mer enn 8 byte"
    if frame.get("bus") not in ("HS", "MS"):
        return "ukjent buss"
    if not 1 <= frame.get("repeat", 1) <= 10:
        return "1-10 repetisjoner"
    if frame.get("repeat", 1) > 1 and frame.get("interval_ms", 0) < 20:
        return "minst 20 ms mellom repetisjoner"
    if real:
        for key, unknown, present in FRAME_FACTS:
            if frame.get(key) is None:
                return unknown
            if frame[key]:
                return present
    return None


def precondition(name: str, state: dict[str, tuple[float, str]], trusted: set[str],
                 confirmations: set[str]) -> str | None:
    """Returns None when satisfied, otherwise why not."""
    if name == "outdoors_confirmed":
        return None if "outdoors" in confirmations else "du må bekrefte at bilen står ute"
    signal = PRECONDITION_SIGNALS.get(name)
    if signal is None:
        return f"ukjent forutsetning {name}"
    test = PRECONDITION_TESTS[name]
    if signal not in state:
        return f"{signal} er ikke målt"
    value, verification = state[signal]
    if verification not in trusted:
        return f"{signal} er ikke verifisert ({verification})"
    return None if test(value) else f"{name} er ikke oppfylt"


def evaluate_control(control_id: str, target: Target, state: dict[str, tuple[float, str]], confirmed: bool,
                     confirmations: frozenset[str] = frozenset(), now: float = 0.0,
                     last_sent: dict[str, float] | None = None) -> ControlDecision:
    if control_id in refused_ids():
        return ControlDecision(False, "avvist i policy v2")
    control = controls().get(control_id)
    if control is None:
        return ControlDecision(False, "ukjent styrefunksjon")
    if control.get("kind") == "automation":
        return ControlDecision(False, "automatikk sender via sin handling, ikke direkte")
    if target is Target.SIMULATOR:
        frame = control.get("simulator_frame")
    else:
        if control["method"] != "driver_request":
            return ControlDecision(False, f"metoden '{control['method']}' er ikke implementert")
        needed = 3 if target is Target.VEHICLE else 2
        if STATUS_RANK.get(control["status"], 0) < needed:
            return ControlDecision(False, f"status '{control['status']}' er for lav for {target.value}")
        frame = control.get("vehicle_frame")
    problem = check_frame(frame, real=target is not Target.SIMULATOR)
    if problem:
        return ControlDecision(False, problem)
    failed = tuple(p for p in (precondition(n, state, SIGNAL_TRUST[target], set(confirmations))
                               for n in control["preconditions"]) if p)
    if failed:
        return ControlDecision(False, "forutsetning ikke oppfylt", failed)
    if not confirmed:
        return ControlDecision(False, "mangler bekreftelse fra deg")
    if last_sent and now - last_sent.get(control_id, -1e9) < MIN_REPEAT_INTERVAL_S:
        return ControlDecision(False, "sendt for under 2 s siden")
    return ControlDecision(True, "tillatt")


@dataclass
class AutoAccess:
    """Fires eas_access once each time the car is seen going into park: speed 0, gear P and EPB applied.

    It arms only after a trusted signal shows the car out of park. Turning it on while the car is
    parked, or connecting to a parked car, does nothing until the next time the car is parked.
    """

    enabled: bool = False
    _armed: bool = False
    log: list[str] = field(default_factory=list)

    def update(self, target: Target, state: dict[str, tuple[float, str]]) -> bool:
        trusted = SIGNAL_TRUST[target]
        reasons = {n: precondition(n, state, trusted, set()) for n in PARK_CONDITIONS}
        if all(r is None for r in reasons.values()):
            fire = self.enabled and self._armed
            self._armed = False
            if fire:
                self.log.append("tilgangshøyde utløst")
            return fire
        if any(r == f"{n} er ikke oppfylt" for n, r in reasons.items()):
            self._armed = True
        return False
