"""Simulated ECUs for the research lab.

ALL VALUES ARE SYNTHETIC. Module names follow the project's ECU matrix so the UI and AI can be
exercised, but addresses outside the OBD-II standard range (0x7E0-0x7EF) are lab-only addresses
(0x6A0-0x6AF) and are NOT claims about the real Discovery 4.
"""
from __future__ import annotations

import math
import random
from dataclasses import dataclass, field

from . import isotp, obd
from .can import CanFrame
from .obd import encode_dtc

SIM_VIN = "DCXSIMULATOR00001"  # 17 chars, deliberately not a real WMI


@dataclass
class VehicleState:
    """Shared physical state the simulated ECUs report from."""

    engine_running: bool = True
    t: float = 0.0
    rpm: float = 750.0
    speed_kmh: float = 0.0
    coolant_c: float = 20.0
    oil_c: float = 18.0
    iat_c: float = 15.0
    ambient_c: float = 8.0
    battery_v: float = 14.2
    map_kpa: float = 101.0
    baro_kpa: float = 100.0
    maf_gs: float = 12.0
    rail_kpa: float = 30_000.0
    load_pct: float = 20.0
    egr_pct: float = 10.0
    fuel_pct: float = 62.0
    pedal_pct: float = 0.0
    fuel_rate_lh: float = 1.4
    soot_load_pct: float = 34.0
    ride_height_mm: dict = field(default_factory=lambda: {"FL": 0.0, "FR": 0.0, "RL": 0.0, "RR": 0.0})
    gear: int = 0
    trans_oil_c: float = 15.0
    # Body state (synthetic). Selector: 0 P, 1 R, 2 N, 3 D. EPB: 0 released, 1 applied.
    selector: int = 0
    epb: int = 1
    ignition: int = 2
    doors: dict = field(default_factory=lambda: {k: 0 for k in ("door_fl", "door_fr", "door_rl", "door_rr", "tailgate", "bonnet")})
    windows: dict = field(default_factory=lambda: {k: 0.0 for k in ("window_fl", "window_fr", "window_rl", "window_rr")})
    window_target: float | None = None
    lights: dict = field(default_factory=lambda: {k: 0 for k in ("side_lights", "headlights_dipped", "headlights_main", "fog_front",
                                                                  "fog_rear", "indicator_left", "indicator_right", "interior_light")})
    eas_mode: int = 0  # 0 normal, 1 access, 2 off-road, 3 extended
    ffbh: int = 0
    seed: int = 4

    def __post_init__(self) -> None:
        self._rng = random.Random(self.seed)

    EAS_TARGET_MM = {0: 0.0, 1: -50.0, 2: 40.0, 3: 55.0}

    def step_body(self, dt: float) -> None:
        # The simulated air suspension leaves raised modes by itself above its speed limits.
        # Off-road above 50 km/h and access above 10 km/h are documented for the D4
        # (docs/research/03 section 3.4). The extended-mode limit is a simplification.
        if self.eas_mode == 2 and self.speed_kmh > 50 or self.eas_mode == 3 and self.speed_kmh > 30:
            self.eas_mode = 0
        if self.eas_mode == 1 and self.speed_kmh > 10:
            self.eas_mode = 0
        target = self.EAS_TARGET_MM[self.eas_mode]
        for k, h in self.ride_height_mm.items():
            step = 25.0 * dt
            self.ride_height_mm[k] = h + max(-step, min(step, target - h))
        if self.window_target is not None:
            done = True
            for k, w in self.windows.items():
                step = 20.0 * dt
                nxt = w + max(-step, min(step, self.window_target - w))
                self.windows[k] = nxt
                done &= abs(nxt - self.window_target) < 0.5
            if done:
                self.window_target = None

    @property
    def eas_moving(self) -> int:
        target = self.EAS_TARGET_MM[self.eas_mode]
        return int(any(abs(h - target) > 1.0 for h in self.ride_height_mm.values()))

    def signal_values(self) -> dict[str, float]:
        """Values for every simulator-profile signal in data/signal_catalog.json."""
        v = {"gear_position": self.selector, "epb_state": self.epb, "ignition_state": self.ignition,
             "eas_height_mode": self.eas_mode, "eas_moving": self.eas_moving, "ambient_temp": self.ambient_c,
             "ffbh_state": self.ffbh}
        v.update(self.doors)
        v.update({k: round(x) for k, x in self.windows.items()})
        v.update(self.lights)
        for corner in ("FL", "FR", "RL", "RR"):
            v[f"eas_height_{corner.lower()}"] = round(self.ride_height_mm[corner])
        return v

    def step(self, dt: float) -> None:
        self.t += dt
        if not self.engine_running:
            self.step_body(dt)
            self.rpm = 0.0
            self.battery_v = max(11.8, self.battery_v - dt * 0.0005)
            return
        # gentle synthetic drive cycle: idle 0-20 s, accelerate, cruise, decelerate (period 120 s)
        phase = self.t % 120.0
        if phase < 20:
            target_speed = 0.0
        elif phase < 45:
            target_speed = (phase - 20) / 25 * 80
        elif phase < 95:
            target_speed = 80 + 5 * math.sin(phase / 7)
        else:
            target_speed = max(0.0, 80 - (phase - 95) / 25 * 80)
        self.speed_kmh += (target_speed - self.speed_kmh) * min(1.0, dt * 0.8)
        self.pedal_pct = max(0.0, min(100.0, (target_speed - self.speed_kmh) * 6 + target_speed * 0.25))
        self.gear = 0 if self.speed_kmh < 3 else min(8, 1 + int(self.speed_kmh / 14))
        parked = phase < 15  # synthetic: parked with EPB for the first 15 s of every cycle
        self.selector, self.epb = (0, 1) if parked else (3, 0)
        self.lights["headlights_dipped"] = 0 if parked else 1
        self.step_body(dt)
        ratio = [0, 4.7, 3.1, 2.1, 1.67, 1.29, 1.0, 0.84, 0.67][self.gear]
        target_rpm = 750 if self.gear == 0 else max(750.0, self.speed_kmh * ratio * 23)
        self.rpm += (target_rpm - self.rpm) * min(1.0, dt * 3)
        self.rpm += self._rng.uniform(-6, 6)
        self.load_pct = max(8.0, min(100.0, 15 + self.pedal_pct * 0.7))
        self.map_kpa = self.baro_kpa + self.load_pct * 1.3
        self.maf_gs = 8 + self.rpm / 60 * self.load_pct / 25
        self.rail_kpa = 25_000 + self.load_pct * 1_200
        self.fuel_rate_lh = 0.9 + self.load_pct * self.rpm / 25_000
        self.egr_pct = max(0.0, 35 - self.load_pct * 0.4)
        self.coolant_c += (89.0 - self.coolant_c) * dt * 0.004
        self.oil_c += (95.0 - self.oil_c) * dt * 0.003
        self.trans_oil_c += (80.0 - self.trans_oil_c) * dt * 0.002
        self.battery_v = 14.1 + self._rng.uniform(-0.05, 0.05)
        self.fuel_pct = max(0.0, self.fuel_pct - self.fuel_rate_lh * dt / 3600 / 82 * 100)
        self.soot_load_pct = min(100.0, self.soot_load_pct + dt * 0.0005)


@dataclass
class SimEcu:
    """Generic simulated ECU answering ISO-TP diagnostic requests."""

    name: str
    req_id: int
    resp_id: int
    state: VehicleState
    dids: dict = field(default_factory=dict)  # did -> bytes or callable(state)->bytes
    dtcs: list = field(default_factory=list)  # (code e.g. "P0087", failure_type, status)
    answers_obd: bool = False
    pad: int = isotp.PAD_BYTE
    response_delay_s: float = 0.002
    _rx: isotp.Reassembler = field(default_factory=isotp.Reassembler)
    _tx_queue: list = field(default_factory=list)  # pending (due_time, frames)
    _cf_pending: list = field(default_factory=list)
    session: int = 1

    # ---- bus plumbing
    def on_frame(self, frame: CanFrame, bus) -> None:
        if frame.can_id == self.req_id or (self.answers_obd and frame.can_id == 0x7DF):
            try:
                if isotp.pci_type(frame.data) is isotp.PCI.FLOW_CONTROL:
                    self._send_pending_cfs(bus)
                    return
                result = self._rx.feed(frame.data)
            except isotp.IsoTpError:
                return  # malformed: a real ECU ignores it
            if result == "FC":
                bus.send(CanFrame(self.resp_id, isotp.flow_control(pad=self.pad)), self)
            elif isinstance(result, bytes):
                functional = frame.can_id == 0x7DF
                resp = self.handle(result, functional)
                if resp is not None:
                    self._tx_queue.append((bus.now + self.response_delay_s, resp))

    def tick(self, now: float, bus) -> None:
        due = [item for item in self._tx_queue if item[0] <= now]
        self._tx_queue = [item for item in self._tx_queue if item[0] > now]
        for _, payload in due:
            frames = isotp.segment(payload, self.pad)
            bus.send(CanFrame(self.resp_id, frames[0]), self)
            self._cf_pending = frames[1:]

    def _send_pending_cfs(self, bus) -> None:
        for f in self._cf_pending:
            bus.send(CanFrame(self.resp_id, f), self)
        self._cf_pending = []

    # ---- diagnostic services
    def handle(self, req: bytes, functional: bool = False) -> bytes | None:
        sid = req[0]
        try:
            if sid in (0x01, 0x02, 0x03, 0x07, 0x09, 0x0A, 0x04):
                if not self.answers_obd:
                    return None if functional else self.negative(sid, 0x11)
                return self.handle_obd(req)
            if functional:
                return None
            handler = {0x22: self.read_did, 0x19: self.read_dtc_info, 0x3E: self.tester_present,
                       0x10: self.session_control, 0x14: self.clear_dtc}.get(sid)
            if handler is None:
                return self.negative(sid, 0x11)
            return handler(req)
        except IndexError:
            return self.negative(sid, 0x13)

    @staticmethod
    def negative(sid: int, nrc: int) -> bytes:
        return bytes([0x7F, sid, nrc])

    def handle_obd(self, req: bytes) -> bytes | None:
        mode = req[0]
        if mode == 0x01:
            pid = req[1]
            data = self.obd_pid(pid)
            return None if data is None else bytes([0x41, pid]) + data
        if mode in (0x03, 0x07, 0x0A):
            want = {0x03: 0x08, 0x07: 0x04, 0x0A: 0x80}[mode]
            codes = [c for c, _ft, st in self.dtcs if st & want and c[0] == "P"]
            return bytes([mode + 0x40, len(codes)]) + b"".join(encode_dtc(c) for c in codes)
        if mode == 0x09 and req[1] == 0x02:
            return bytes([0x49, 0x02, 0x01]) + SIM_VIN.encode()
        if mode == 0x09 and req[1] == 0x0A:
            return bytes([0x49, 0x0A, 0x01]) + f"{self.name}-SIM".encode().ljust(20, b"\x00")
        if mode == 0x04:
            self.dtcs.clear()
            return bytes([0x44])
        return self.negative(mode, 0x12)

    def supported_pids(self) -> set[int]:
        return set()

    def obd_pid(self, pid: int) -> bytes | None:
        supported = self.supported_pids()
        if pid in (0x00, 0x20, 0x40, 0x60):
            bits = 0
            for p in supported | {0x20, 0x40, 0x60}:
                if pid < p <= pid + 32:
                    bits |= 1 << (32 - (p - pid))
            return bits.to_bytes(4, "big") if bits else None
        if pid not in supported:
            return None
        if pid == 0x01:
            confirmed = sum(1 for c, _f, st in self.dtcs if st & 0x08)
            mil = any(st & 0x80 for _c, _f, st in self.dtcs)
            return bytes([(0x80 if mil else 0) | min(confirmed, 0x7F), 0x08, 0x00, 0x00])
        if pid == 0x1C:
            return bytes([6])  # EOBD
        value = self.pid_value(pid)
        return obd.pid_catalog()[pid].encode(value)

    def pid_value(self, pid: int) -> float:
        raise KeyError(pid)

    def read_did(self, req: bytes) -> bytes:
        if len(req) < 3 or (len(req) - 1) % 2:
            return self.negative(0x22, 0x13)
        out = bytearray([0x62])
        for i in range(1, len(req), 2):
            did = int.from_bytes(req[i : i + 2], "big")
            value = self.dids.get(did)
            if value is None:
                return self.negative(0x22, 0x31)
            out += did.to_bytes(2, "big") + (value(self.state) if callable(value) else value)
        return bytes(out)

    def read_dtc_info(self, req: bytes) -> bytes:
        sub = req[1]
        if sub == 0x02:
            mask = req[2]
            body = b"".join(encode_dtc(c) + bytes([ft, st]) for c, ft, st in self.dtcs if st & mask)
            return bytes([0x59, 0x02, 0xFF]) + body
        if sub == 0x01:
            mask = req[2]
            n = sum(1 for _c, _f, st in self.dtcs if st & mask)
            return bytes([0x59, 0x01, 0xFF, 0x01]) + n.to_bytes(2, "big")
        if sub == 0x0A:
            return bytes([0x59, 0x0A, 0xFF]) + b"".join(encode_dtc(c) + bytes([ft, st]) for c, ft, st in self.dtcs)
        return self.negative(0x19, 0x12)

    def tester_present(self, req: bytes) -> bytes | None:
        if req[1] & 0x80:
            return None
        return bytes([0x7E, 0x00])

    def session_control(self, req: bytes) -> bytes | None:
        sub = req[1] & 0x7F
        if sub not in (0x01, 0x03):
            return self.negative(0x10, 0x12)
        self.session = sub
        if req[1] & 0x80:
            return None
        return bytes([0x50, sub, 0x00, 0x32, 0x01, 0xF4])

    def clear_dtc(self, req: bytes) -> bytes:
        self.dtcs.clear()
        return bytes([0x54])


def _ascii(text: str, n: int | None = None) -> bytes:
    raw = text.encode("ascii")
    return raw if n is None else raw.ljust(n, b" ")[:n]


class SimEcm(SimEcu):
    PIDS = {0x01, 0x04, 0x05, 0x0B, 0x0C, 0x0D, 0x0F, 0x10, 0x1C, 0x1F, 0x21, 0x23, 0x2C, 0x2F, 0x30, 0x31,
            0x33, 0x42, 0x46, 0x49, 0x4D, 0x4E, 0x5C, 0x5E}

    def supported_pids(self) -> set[int]:
        return self.PIDS

    def pid_value(self, pid: int) -> float:
        s = self.state
        return {0x04: s.load_pct, 0x05: s.coolant_c, 0x0B: s.map_kpa, 0x0C: s.rpm, 0x0D: s.speed_kmh,
                0x0F: s.iat_c, 0x10: s.maf_gs, 0x1F: s.t, 0x21: 0, 0x23: s.rail_kpa, 0x2C: s.egr_pct,
                0x2F: s.fuel_pct, 0x30: 12, 0x31: 1840, 0x33: s.baro_kpa, 0x42: s.battery_v,
                0x46: s.ambient_c, 0x49: s.pedal_pct, 0x4D: 0, 0x4E: 3600, 0x5C: s.oil_c,
                0x5E: s.fuel_rate_lh}[pid]


class SimTcm(SimEcu):
    PIDS = {0x01, 0x0D, 0x1C}

    def supported_pids(self) -> set[int]:
        return self.PIDS

    def pid_value(self, pid: int) -> float:
        return {0x0D: self.state.speed_kmh}[pid]


def build_vehicle(state: VehicleState | None = None, with_faults: bool = True) -> tuple[VehicleState, list[SimEcu]]:
    """Create the standard simulated Discovery 4 module set used by tests and the demo."""
    s = state or VehicleState()
    ident = {
        0xF190: _ascii(SIM_VIN),
        0xF188: _ascii("SIM-ECM-SW-0001", 15),
        0xF18C: _ascii("SN000000001", 11),
    }
    ecm = SimEcm("ECM", 0x7E0, 0x7E8, s, dict(ident), answers_obd=True)
    # Lab-only manufacturer DIDs (0xDDxx range chosen to avoid implying real JLR identifiers)
    ecm.dids[0xDD01] = lambda st: int(st.soot_load_pct * 10).to_bytes(2, "big")  # DPF soot load 0.1 %
    ecm.dids[0xDD02] = lambda st: int(st.battery_v * 1000).to_bytes(2, "big")
    tcm = SimTcm("TCM", 0x7E1, 0x7E9, s, {0xF190: _ascii(SIM_VIN), 0xF188: _ascii("SIM-TCM-SW-0001", 15)},
                 answers_obd=True)
    tcm.dids[0xDD10] = lambda st: bytes([st.gear])
    tcm.dids[0xDD11] = lambda st: bytes([int(st.trans_oil_c + 40)])
    abs_ = SimEcu("ABS", 0x6A0, 0x6A8, s, {0xF188: _ascii("SIM-ABS-SW-0001", 15)})
    susp = SimEcu("RAS", 0x6A1, 0x6A9, s, {0xF188: _ascii("SIM-SUSP-SW-001", 15)})
    for i, corner in enumerate(("FL", "FR", "RL", "RR")):
        susp.dids[0xDD20 + i] = (lambda c: (lambda st: int(st.ride_height_mm[c] + 32768).to_bytes(2, "big")))(corner)
    bcm = SimEcu("BCM", 0x6A2, 0x6AA, s, {0xF188: _ascii("SIM-BCM-SW-0001", 15)})
    ipc = SimEcu("IPC", 0x6A3, 0x6AB, s, {0xF188: _ascii("SIM-IPC-SW-0001", 15)})
    if with_faults:
        # synthetic faults to exercise the UI and AI (not real fault history)
        ecm.dtcs = [("P2002", 0x00, 0x2C), ("P0087", 0x16, 0x09)]
        susp.dtcs = [("C1A20", 0x64, 0x08)]
        bcm.dtcs = [("U0100", 0x87, 0x28)]
    return s, [ecm, tcm, abs_, susp, bcm, ipc]


@dataclass
class BroadcastGenerator:
    """Periodic synthetic broadcast traffic for signal-discovery experiments.

    Encodings are deliberately simple and DOCUMENTED HERE so analysis tools can be validated
    against ground truth. They are not real Discovery 4 signals.
    """

    state: VehicleState
    name: str = "broadcast"
    _next: dict = field(default_factory=dict)
    counters: dict = field(default_factory=dict)
    schedule: dict = field(default_factory=lambda: {0x0A0: 0.010, 0x0B4: 0.020, 0x1C2: 0.100, 0x3E8: 1.000,
                                                    0x6A0: 0.100, 0x6B0: 0.200, 0x6C0: 0.100, 0x6D0: 0.100, 0x6E0: 1.000})

    # Synthetic switch-request frames the simulated car obeys (see data/control_catalog.json simulator_frame).
    SWITCH_IDS = (0x6F0, 0x6F1, 0x6F2, 0x6F3)

    def on_frame(self, frame, bus) -> None:
        if frame.can_id in self.SWITCH_IDS and frame.data:
            apply_switch(self.state, frame.can_id, frame.data[0])

    def tick(self, now: float, bus) -> None:
        for cid, period in self.schedule.items():
            if now + 1e-9 >= self._next.get(cid, 0.0):
                self._next[cid] = now + period
                bus.send(CanFrame(cid, self.payload(cid)), self)

    def payload(self, cid: int) -> bytes:
        s = self.state
        if cid in CATALOG_IDS:
            return catalog_payload(cid, s)
        c = self.counters[cid] = (self.counters.get(cid, -1) + 1) & 0x0F
        if cid == 0x0A0:  # bytes 0-1: rpm*4 big-endian, byte 7 low nibble: rolling counter
            raw = int(s.rpm * 4) & 0xFFFF
            body = bytes([raw >> 8, raw & 0xFF, int(s.pedal_pct * 2.55) & 0xFF, 0, 0, 0, 0, c])
        elif cid == 0x0B4:  # bytes 0-1: speed*100 big-endian
            raw = int(s.speed_kmh * 100) & 0xFFFF
            body = bytes([raw >> 8, raw & 0xFF, s.gear, 0, 0, 0, 0, c])
        elif cid == 0x1C2:  # byte 0: coolant+40, byte 1: oil+40
            body = bytes([int(s.coolant_c + 40) & 0xFF, int(s.oil_c + 40) & 0xFF, 0, 0])
        else:  # 0x3E8: byte 0..1: battery mV
            raw = int(s.battery_v * 1000)
            body = bytes([raw >> 8, raw & 0xFF])
        if cid in (0x0A0, 0x0B4):  # last byte high nibble: xor checksum of bytes 0..6
            x = 0
            for b in body[:7]:
                x ^= b
            body = body[:7] + bytes([((x & 0x0F) << 4) | (body[7] & 0x0F)])
        return body


CATALOG_IDS = (0x6A0, 0x6B0, 0x6C0, 0x6D0, 0x6E0)
CATALOG_LENGTHS = {0x6A0: 4, 0x6B0: 4, 0x6C0: 2, 0x6D0: 6, 0x6E0: 2}


def catalog_payload(cid: int, state: VehicleState) -> bytes:
    """Encodes body frames straight from the signal catalog's simulator layouts, so the catalog and the
    simulator cannot drift apart."""
    from .signals import catalog

    values = state.signal_values()
    data = bytearray(CATALOG_LENGTHS[cid])
    for sig in catalog().values():
        lay = sig.layout("simulator")
        if lay and lay.can_id == cid and sig.id in values:
            lay.encode_into(data, values[sig.id])
    return bytes(data)


def apply_switch(state: VehicleState, cid: int, cmd: int) -> None:
    """Simulated car reacting to a switch request, with its own interlocks (speed limits)."""
    if cid == 0x6F0:
        if cmd == 1 and state.speed_kmh < 40:
            state.eas_mode = {1: 0, 0: 2, 2: 3}.get(state.eas_mode, state.eas_mode)
        elif cmd == 2:
            state.eas_mode = {3: 2, 2: 0, 0: 1 if state.speed_kmh < 8 else 0}.get(state.eas_mode, state.eas_mode)
        elif cmd == 3 and state.speed_kmh < 8:
            state.eas_mode = 1
    elif cid == 0x6F1 and cmd in (1, 2):
        state.window_target = 100.0 if cmd == 1 else 0.0
    elif cid == 0x6F2 and cmd == 1:
        state.lights["interior_light"] ^= 1
    elif cid == 0x6F3:
        state.ffbh = 2 if cmd == 1 else 0 if cmd == 2 else state.ffbh


@dataclass
class StateNode:
    """Advances VehicleState with bus time."""

    state: VehicleState
    name: str = "physics"
    _last: float = 0.0

    def on_frame(self, frame, bus) -> None:
        pass

    def tick(self, now: float, bus) -> None:
        self.state.step(now - self._last)
        self._last = now
