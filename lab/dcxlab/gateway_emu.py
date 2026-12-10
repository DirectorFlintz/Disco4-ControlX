"""DCX gateway emulator: the ESP32 gateway's protocol logic, running against the virtual bus.

Used for (1) end-to-end tests without hardware and (2) a TCP server the iOS app in the
iOS Simulator can connect to (Core Bluetooth does not work in the iOS Simulator).
"""
from __future__ import annotations

import os
import socket
import struct
import threading
import time
from dataclasses import dataclass, field

from . import control_policy, link
from .can import CanFrame
from .diag_client import DiagClient
from .ecu_sim import BroadcastGenerator, StateNode, build_vehicle
from .link import (ControlRequest, ControlResult, ControlStatus, DiagRequest, DiagResponse, DiagStatus, ErrorCode,
                   Frame, HelloAck, Mode, MsgType)
from .policy import Target, evaluate
from .signals import StatusTracker, catalog as signal_catalog
from .vbus import VirtualBus

FIRMWARE = "dcx-gw-emu 0.1.0"
DEFAULT_PSK = bytes(range(32))  # lab-only key; real devices get a random PSK at provisioning


@dataclass
class GatewayEmulator:
    psk: bytes = DEFAULT_PSK
    max_payload: int = 166
    bus: VirtualBus = field(default_factory=VirtualBus)
    policy_target: Target = Target.VEHICLE  # emulate real gateway: always vehicle policy
    control_target: Target = Target.VEHICLE  # policy v2 target; tests switch to SIMULATOR
    send: callable = None  # set by transport: send(bytes)
    mode: Mode = Mode.IDLE
    authenticated: bool = False
    seq: int = 0
    rx_count: int = 0
    tx_count: int = 0
    log: list = field(default_factory=list)
    _client_nonce: bytes = b""
    _gw_nonce: bytes = b""
    _reasm: link.Reassembler = field(default_factory=link.Reassembler)
    _auth_failures: int = 0
    _t0: float = field(default_factory=time.monotonic)
    _pending_frames: list = field(default_factory=list)
    _diag: DiagClient = field(default_factory=DiagClient)
    filters: list = field(default_factory=list)
    _last_confirm: int = 0
    _last_sent: dict = field(default_factory=dict)
    tracker: StatusTracker | None = None

    def __post_init__(self) -> None:
        self.tracker = StatusTracker(control_policy.signal_profile(self.control_target))
        self.state, ecus = build_vehicle()
        for node in [StateNode(self.state), *ecus, BroadcastGenerator(self.state)]:
            self.bus.attach(node)
        self.bus.attach(self._Tap(self))

    class _Tap:
        """Bus listener feeding PASSIVE mode capture."""

        name = "gateway-tap"

        def __init__(self, gw: "GatewayEmulator"):
            self.gw = gw

        def on_frame(self, frame: CanFrame, bus) -> None:
            gw = self.gw
            gw.rx_count += 1
            if frame.bus == 0 and not frame.extended:
                gw.tracker.feed(frame.can_id, frame.data, frame.timestamp)
            if gw.mode is Mode.PASSIVE and gw._match_filters(frame.can_id):
                rec = link.CanRecord(int(frame.timestamp * 1e6), frame.can_id, frame.extended, 0, frame.data)
                gw._pending_frames.append(rec)
                if len(gw.log) < 50_000:
                    gw.log.append(rec)

        def tick(self, now, bus) -> None:
            pass

    def _match_filters(self, can_id: int) -> bool:
        return not self.filters or any((can_id & m) == (i & m) for i, m in self.filters)

    def now_ms(self) -> int:
        return int((time.monotonic() - self._t0) * 1000) & 0xFFFFFFFF

    def _emit(self, mtype: MsgType, payload: bytes) -> None:
        self.seq = (self.seq + 1) & 0xFFFF
        for raw in link.fragment(mtype, self.seq, self.now_ms(), payload, self.max_payload):
            self.send(raw)

    def error(self, code: ErrorCode, msg: str) -> None:
        self._emit(MsgType.ERROR, link.encode_error(code, msg))

    # ------------------------------------------------------------------ inbound
    def receive(self, raw: bytes) -> None:
        try:
            msg = self._reasm.feed(raw)
        except link.LinkError as exc:
            self.error(exc.code, str(exc))
            return
        if msg is not None:
            self.handle(msg)

    def handle(self, msg: link.Message) -> None:
        t = msg.type
        if t == MsgType.HELLO:
            try:
                _ver, self._client_nonce = link.decode_hello(msg.payload)
            except link.LinkError as exc:
                self.error(exc.code, str(exc))
                return
            self._gw_nonce = os.urandom(16)
            self.authenticated = False
            self._last_confirm = 0
            caps = link.Caps.PASSIVE_CAPTURE | link.Caps.DIAG_READ | link.Caps.LOG_STORAGE | \
                link.Caps.BATTERY_MONITOR | link.Caps.SIMULATOR | link.Caps.CONTROL
            self._emit(MsgType.HELLO_ACK, HelloAck(1, int(caps), self._gw_nonce, int(self.mode), FIRMWARE).encode())
            return
        if t == MsgType.AUTH:
            expected = link.auth_mac(self.psk, self._client_nonce, self._gw_nonce) if self._gw_nonce else None
            import hmac as _h

            ok = expected is not None and len(msg.payload) == 16 and _h.compare_digest(expected, msg.payload)
            self.authenticated = ok
            if not ok:
                self._auth_failures += 1
            self._emit(MsgType.AUTH_RESULT, struct.pack("<BI", 0 if ok else 1, 0xC0FFEE if ok else 0))
            return
        if not self.authenticated:
            self.error(ErrorCode.NOT_AUTHENTICATED, "authenticate first")
            return
        if t == MsgType.MODE_SET:
            if len(msg.payload) != 1 or msg.payload[0] not in (0, 1, 2):
                self.error(ErrorCode.INVALID_PAYLOAD, "bad mode")
                return
            self.mode = Mode(msg.payload[0])
            self._emit(MsgType.MODE_STATE, bytes([int(self.mode), 0]))
        elif t == MsgType.FILTER_SET:
            n = msg.payload[0] if msg.payload else 0
            if len(msg.payload) != 1 + 8 * n:
                self.error(ErrorCode.INVALID_PAYLOAD, "bad filter list")
                return
            self.filters = [struct.unpack_from("<II", msg.payload, 1 + 8 * i) for i in range(n)]
            self._emit(MsgType.ACK, struct.pack("<HB", msg.seq, 0))
        elif t == MsgType.DIAG_REQUEST:
            self._diag_request(msg.payload)
        elif t == MsgType.CONTROL_REQUEST:
            self._control_request(msg.payload)
        elif t == MsgType.LOG_SYNC_REQUEST:
            (start,) = struct.unpack_from("<I", msg.payload)
            idx = start
            chunk = max(1, (self.max_payload - 5) // 18)
            while idx < len(self.log):
                recs = self.log[idx : idx + chunk]
                self._emit(MsgType.LOG_CHUNK, struct.pack("<IB", idx, len(recs)) + b"".join(r.encode() for r in recs))
                idx += len(recs)
            self._emit(MsgType.LOG_SYNC_DONE, struct.pack("<I", len(self.log)))
        elif t in (MsgType.ACK, MsgType.ERROR):
            pass
        else:
            self.error(ErrorCode.UNSUPPORTED_TYPE, f"type 0x{t:02X}")

    def _diag_request(self, payload: bytes) -> None:
        try:
            req = DiagRequest.decode(payload)
        except link.LinkError as exc:
            self.error(exc.code, str(exc))
            return
        if self.mode is not Mode.DIAG_READ:
            self._emit(MsgType.DIAG_RESPONSE, DiagResponse(req.corr, DiagStatus.WRONG_MODE, 0, b"").encode())
            return
        decision = evaluate(self.policy_target, req.tx_id, req.request)
        if not decision.allowed:
            self._emit(MsgType.DIAG_RESPONSE,
                       DiagResponse(req.corr, DiagStatus.POLICY_REJECTED, 0, decision.reason.encode()).encode())
            return
        self.tx_count += 1
        if req.tx_id == 0x7DF:
            # Functional request: one DIAG_RESPONSE per responding ECU, same correlation id.
            results = self._diag.request(self.bus, req.tx_id, range(0x7E8, 0x7F0), req.request,
                                         timeout=req.timeout_ms / 1000, collect_all=True)
            answered = [r for r in results if r.ok]
            if not answered:
                self._emit(MsgType.DIAG_RESPONSE, DiagResponse(req.corr, DiagStatus.TIMEOUT, 0, b"").encode())
            for r in answered:
                status = DiagStatus.NEGATIVE if r.response[0] == 0x7F else DiagStatus.OK
                self._emit(MsgType.DIAG_RESPONSE, DiagResponse(req.corr, status, r.rx_id, r.response).encode())
            return
        result = self._diag.request(self.bus, req.tx_id, req.rx_id, req.request, timeout=req.timeout_ms / 1000)
        if not result.ok:
            status = DiagStatus.TIMEOUT if result.error == "timeout" else DiagStatus.BUS_ERROR
            self._emit(MsgType.DIAG_RESPONSE, DiagResponse(req.corr, status, 0, b"").encode())
            return
        status = DiagStatus.NEGATIVE if result.response[0] == 0x7F else DiagStatus.OK
        self._emit(MsgType.DIAG_RESPONSE, DiagResponse(req.corr, status, result.rx_id, result.response).encode())

    def _control_request(self, payload: bytes) -> None:
        """Policy v2 on the gateway (C: handle_control_request). The app sends a key, never CAN bytes."""
        try:
            req = ControlRequest.decode(payload)
        except link.LinkError as exc:
            self.error(exc.code, str(exc))
            return

        def reply(status: ControlStatus, message: str, readback: int = link.READBACK_UNKNOWN) -> None:
            self._emit(MsgType.CONTROL_RESULT, ControlResult(req.corr, int(status), readback, message).encode())

        if self.mode is not Mode.DIAG_READ:
            reply(ControlStatus.WRONG_MODE, "gatewayen er ikke i DIAG_READ")
            return
        confirmed = req.confirm > self._last_confirm
        if confirmed:
            self._last_confirm = req.confirm  # each confirmation counts once
        target, now = self.control_target, self.bus.now
        state = self.tracker.state(now, control_policy.SIGNAL_MAX_AGE_S)
        conf = {"outdoors"} if req.confirmations & link.Confirm.OUTDOORS else set()
        d = control_policy.evaluate_control(req.control_id, target, state, confirmed, frozenset(conf), now,
                                            self._last_sent)
        if not d.allowed:
            status = ControlStatus.PRECONDITION_FAILED if d.failed else ControlStatus.POLICY_REJECTED
            reply(status, control_policy.result_message(d))
            return
        frame = control_policy.control_frame(req.control_id, target)
        if frame["bus"] != "HS":
            reply(ControlStatus.POLICY_REJECTED, "styring på MS-CAN støttes ikke: MS-CAN er bare lytting i fastvaren")
            return
        self._last_sent[req.control_id] = now
        data, can_id = bytes.fromhex(frame["data"]), int(frame["can_id"], 16)
        repeat = frame.get("repeat", 1)
        for i in range(repeat):
            self.bus.send(CanFrame(can_id, data))
            self.tx_count += 1
            self.bus.run(frame.get("interval_ms", 0) / 1000 if i < repeat - 1 else 0.001)
        reply(ControlStatus.SENT, "sendt", self._readback(req.control_id))

    def _readback(self, control_id: str) -> int:
        """Last trusted value of the control's readback signal x1000, or READBACK_UNKNOWN."""
        sid = control_policy.controls()[control_id].get("readback")
        state = self.tracker.state(self.bus.now, control_policy.SIGNAL_MAX_AGE_S)
        if sid not in state or sid not in signal_catalog():
            return link.READBACK_UNKNOWN
        value, verification = state[sid]
        if verification not in control_policy.SIGNAL_TRUST[self.control_target]:
            return link.READBACK_UNKNOWN
        return max(-(2**31) + 1, min(2**31 - 1, round(value * 1000)))

    # ------------------------------------------------------------------ periodic
    def status(self) -> link.Status:
        return link.Status(int(self.state.battery_v * 1000), int(self.mode), 1, self.rx_count, self.tx_count,
                           0, 0, min(100, len(self.log) * 100 // 50_000), 31, self.now_ms() // 1000, len(self.log))

    def pump(self, seconds: float = 0.05) -> None:
        """Advance simulated time and flush captured frames + status."""
        self.bus.run(seconds)
        if self.authenticated and self._pending_frames:
            per_msg = max(1, (self.max_payload - 1) // 18)
            while self._pending_frames:
                batch, self._pending_frames = self._pending_frames[:per_msg], self._pending_frames[per_msg:]
                self._emit(MsgType.CAN_FRAMES, link.encode_can_frames(batch))
        elif not self.authenticated:
            self._pending_frames.clear()


@dataclass
class LinkClient:
    """Phone-side protocol client used by tests (the Swift app has its own implementation)."""

    psk: bytes = DEFAULT_PSK
    max_payload: int = 166
    send: callable = None
    seq: int = 0
    inbox: list = field(default_factory=list)
    _reasm: link.Reassembler = field(default_factory=link.Reassembler)
    nonce: bytes = field(default_factory=lambda: os.urandom(16))

    def receive(self, raw: bytes) -> None:
        msg = self._reasm.feed(raw)
        if msg is not None:
            self.inbox.append(msg)

    def emit(self, mtype: MsgType, payload: bytes) -> int:
        self.seq = (self.seq + 1) & 0xFFFF
        for raw in link.fragment(mtype, self.seq, 0, payload, self.max_payload):
            self.send(raw)
        return self.seq

    def take(self, mtype: MsgType) -> list[link.Message]:
        hits = [m for m in self.inbox if m.type == mtype]
        self.inbox = [m for m in self.inbox if m.type != mtype]
        return hits


def connect_pair(psk_client: bytes = DEFAULT_PSK, max_payload: int = 166) -> tuple[GatewayEmulator, LinkClient]:
    gw = GatewayEmulator(max_payload=max_payload)
    cl = LinkClient(psk=psk_client, max_payload=max_payload)
    gw.send = cl.receive
    cl.send = gw.receive
    return gw, cl


def handshake(gw: GatewayEmulator, cl: LinkClient) -> bool:
    cl.emit(MsgType.HELLO, link.encode_hello(cl.nonce))
    ack = HelloAck.decode(cl.take(MsgType.HELLO_ACK)[-1].payload)
    cl.emit(MsgType.AUTH, link.auth_mac(cl.psk, cl.nonce, ack.gw_nonce))
    res = cl.take(MsgType.AUTH_RESULT)[-1].payload
    return res[0] == 0


# ---------------------------------------------------------------------- TCP server

def serve_tcp(host: str = "127.0.0.1", port: int = 7070, realtime: bool = True) -> None:
    """Serve one client at a time over TCP using the DCX Link stream framing."""
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((host, port))
    srv.listen(1)
    print(f"DCX gateway emulator lytter på {host}:{port} (PSK = lab-nøkkel, policy = vehicle)")
    while True:
        conn, addr = srv.accept()
        print(f"klient tilkoblet: {addr}")
        gw = GatewayEmulator(max_payload=480)
        lock = threading.Lock()

        def send(raw: bytes, conn=conn) -> None:
            try:
                conn.sendall(raw)
            except OSError:
                pass

        gw.send = send
        stop = threading.Event()

        def ticker(gw=gw) -> None:
            last_status = 0.0
            while not stop.is_set():
                with lock:
                    gw.pump(0.05)
                    if gw.authenticated and time.monotonic() - last_status >= 1.0:
                        gw._emit(MsgType.STATUS, gw.status().encode())
                        last_status = time.monotonic()
                if realtime:
                    time.sleep(0.05)

        th = threading.Thread(target=ticker, daemon=True)
        th.start()
        dec = link.StreamDecoder()
        try:
            while True:
                data = conn.recv(4096)
                if not data:
                    break
                for raw in dec.feed(data):
                    with lock:
                        gw.receive(raw)
        except OSError:
            pass
        finally:
            stop.set()
            conn.close()
            print("klient frakoblet")
