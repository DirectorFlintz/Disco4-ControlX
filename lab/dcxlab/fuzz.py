"""Fuzzing of OUR OWN parsers and simulator. Refuses to run against anything but the simulator."""
from __future__ import annotations

import random
from dataclasses import dataclass, field

from . import isotp, link
from .ecu_sim import build_vehicle
from .policy import Target, evaluate


@dataclass
class FuzzReport:
    iterations: int = 0
    crashes: list = field(default_factory=list)
    stats: dict = field(default_factory=dict)

    @property
    def ok(self) -> bool:
        return not self.crashes


def _guard(target: Target) -> None:
    if target is not Target.SIMULATOR:
        raise PermissionError("fuzzing er kun tillatt mot simulatoren")


def fuzz_link_decoder(iterations: int = 20_000, seed: int = 1, target: Target = Target.SIMULATOR) -> FuzzReport:
    _guard(target)
    rng = random.Random(seed)
    rep = FuzzReport()
    valid = link.Frame(0x30, 7, 1234, b"\x01\x02\x03").encode()
    reasm = link.Reassembler()
    rejected = accepted = 0
    for _ in range(iterations):
        rep.iterations += 1
        mode = rng.random()
        if mode < 0.4:
            raw = bytearray(valid)
            for _ in range(rng.randint(1, 4)):
                raw[rng.randrange(len(raw))] = rng.randrange(256)
            raw = bytes(raw)
        elif mode < 0.7:
            raw = bytes(rng.randrange(256) for _ in range(rng.randint(0, 64)))
        else:
            plen = rng.randint(0, 40)
            raw = link.Frame(rng.randrange(256), rng.randrange(65536), rng.randrange(2**32),
                             bytes(rng.randrange(256) for _ in range(plen)), rng.randrange(256),
                             rng.randrange(4), rng.randint(1, 4)).encode() if rng.random() < 0.9 else b""
        try:
            reasm.feed(raw)
            accepted += 1
        except link.LinkError:
            rejected += 1
        except Exception as exc:  # anything else is a robustness bug
            rep.crashes.append((raw.hex(), repr(exc)))
    rep.stats = {"accepted": accepted, "rejected": rejected}
    return rep


def fuzz_isotp(iterations: int = 20_000, seed: int = 2, target: Target = Target.SIMULATOR) -> FuzzReport:
    _guard(target)
    rng = random.Random(seed)
    rep = FuzzReport()
    r = isotp.Reassembler()
    for _ in range(iterations):
        rep.iterations += 1
        frame = bytes(rng.randrange(256) for _ in range(rng.randint(0, 8)))
        try:
            r.feed(frame)
        except isotp.IsoTpError:
            pass
        except Exception as exc:
            rep.crashes.append((frame.hex(), repr(exc)))
    return rep


def fuzz_simulated_ecus(iterations: int = 5_000, seed: int = 3, target: Target = Target.SIMULATOR) -> FuzzReport:
    """Random UDS/OBD requests straight into simulated ECU handlers; checks invariants."""
    _guard(target)
    rng = random.Random(seed)
    rep = FuzzReport()
    _state, ecus = build_vehicle()
    nrc_seen: dict[int, int] = {}
    blocked_by_policy = 0
    for _ in range(iterations):
        rep.iterations += 1
        ecu = rng.choice(ecus)
        req = bytes(rng.randrange(256) for _ in range(rng.randint(1, 8)))
        if not evaluate(Target.VEHICLE, ecu.req_id, req).allowed:
            blocked_by_policy += 1
        try:
            resp = ecu.handle(req)
        except Exception as exc:
            rep.crashes.append((ecu.name, req.hex(), repr(exc)))
            continue
        if resp is not None:
            if resp[0] == 0x7F:
                if len(resp) != 3 or resp[1] != req[0]:
                    rep.crashes.append((ecu.name, req.hex(), f"malformed NRC {resp.hex()}"))
                nrc_seen[resp[2]] = nrc_seen.get(resp[2], 0) + 1
            elif resp[0] != (req[0] + 0x40) & 0xFF:
                rep.crashes.append((ecu.name, req.hex(), f"wrong positive SID {resp.hex()}"))
    rep.stats = {"nrc_histogram": nrc_seen, "would_be_blocked_on_vehicle": blocked_by_policy}
    return rep
