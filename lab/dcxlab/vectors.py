"""Generate cross-language test vectors (Python is the reference implementation)."""
from __future__ import annotations

import json
from pathlib import Path

from . import link
from .link import DiagRequest, DiagResponse, Frame, HelloAck, MsgType, Status
from .policy import Target, evaluate

SPEC_DIR = Path(__file__).resolve().parents[2] / "spec" / "test-vectors"
FW_DIR = Path(__file__).resolve().parents[2] / "firmware" / "host-tests"


def link_vectors() -> dict:
    v = {"crc16": [], "frames": [], "fragmentation": [], "auth": [], "payloads": []}
    for text in (b"123456789", b"", b"\x00", b"DCX", bytes(range(64))):
        v["crc16"].append({"input": text.hex(), "crc": link.crc16_ccitt_false(text)})
    samples = [
        Frame(MsgType.HELLO, 1, 0, link.encode_hello(bytes(range(16)))),
        Frame(MsgType.MODE_SET, 2, 1000, b"\x01", int(link.Flags.ACK_REQ)),
        Frame(MsgType.STATUS, 65535, 0xFFFFFFFF, Status(12650, 1, 1, 1000, 2, 0, 0, 3, 31, 3600, 77).encode()),
        Frame(MsgType.DIAG_REQUEST, 42, 123456, DiagRequest(7, 0, 0x7E0, 0x7E8, 500, bytes([0x22, 0xF1, 0x90])).encode()),
        Frame(MsgType.ERROR, 5, 99, link.encode_error(link.ErrorCode.BAD_FRAME, "crc")),
    ]
    for f in samples:
        v["frames"].append({"type": f.type, "seq": f.seq, "timestamp_ms": f.timestamp_ms, "flags": f.flags,
                            "payload": f.payload.hex(), "encoded": f.encode().hex()})
    big = bytes((i * 7 + 3) & 0xFF for i in range(400))
    for max_payload in (20, 166, 400):
        frags = link.fragment(MsgType.LOG_CHUNK, 300, 5000, big, max_payload)
        v["fragmentation"].append({"type": int(MsgType.LOG_CHUNK), "seq": 300, "timestamp_ms": 5000,
                                   "payload": big.hex(), "max_payload": max_payload,
                                   "fragments": [x.hex() for x in frags]})
    psk = bytes(range(32))
    cn, gn = bytes([0xA5] * 16), bytes(range(100, 116))
    v["auth"].append({"psk": psk.hex(), "client_nonce": cn.hex(), "gw_nonce": gn.hex(),
                      "mac": link.auth_mac(psk, cn, gn).hex()})
    ack = HelloAck(1, 0x2F, gn, 1, "dcx-gw 0.1.0")
    v["payloads"].append({"kind": "hello_ack", "encoded": ack.encode().hex(), "caps": ack.caps,
                          "gw_nonce": gn.hex(), "mode": 1, "firmware": ack.firmware})
    resp = DiagResponse(7, 0, 0x7E8, bytes([0x62, 0xF1, 0x90]) + b"DCXSIMULATOR00001")
    v["payloads"].append({"kind": "diag_response", "encoded": resp.encode().hex(), "corr": 7, "status": 0,
                          "rx_id": 0x7E8, "response": resp.response.hex()})
    recs = [link.CanRecord(1_000, 0x0A0, False, 0, bytes([1, 2, 3, 4, 5, 6, 7, 8])),
            link.CanRecord(2_500, 0x18DAF110, True, 1, bytes([0x02, 0x10, 0x01]))]
    v["payloads"].append({"kind": "can_frames", "encoded": link.encode_can_frames(recs).hex(),
                          "records": [{"ts_us": r.ts_us, "id": r.can_id, "extended": r.extended, "bus": r.bus,
                                       "data": r.data.hex()} for r in recs]})
    return v


POLICY_CASES = [
    ("vehicle", 0x7DF, "0100"), ("vehicle", 0x7DF, "010C"), ("vehicle", 0x7DF, "03"), ("vehicle", 0x7DF, "0902"),
    ("vehicle", 0x7DF, "04"), ("vehicle", 0x7DF, "22F190"), ("vehicle", 0x7E0, "22F190"),
    ("vehicle", 0x7E0, "22F190F188"), ("vehicle", 0x7E0, "22F1"), ("vehicle", 0x7E0, "1902FF"),
    ("vehicle", 0x7E0, "1914FF"), ("vehicle", 0x7E0, "3E80"), ("vehicle", 0x7E0, "3E01"),
    ("vehicle", 0x7E0, "1001"), ("vehicle", 0x7E0, "1003"), ("vehicle", 0x7E0, "1002"),
    ("vehicle", 0x7E0, "2701"), ("vehicle", 0x7E0, "2EF19000"), ("vehicle", 0x7E0, "310101FF"),
    ("vehicle", 0x7E0, "1101"), ("vehicle", 0x7E0, "14FFFFFF"), ("vehicle", 0x7E0, "3401"),
    ("vehicle", 0x7E0, "8502"), ("vehicle", 0x7E0, "2801"), ("vehicle", 0x7E0, "23"),
    ("vehicle", 0x7E0, "AB"), ("vehicle", 0x7E0, ""), ("vehicle", 0x6A0, "22F188"),
    ("vehicle", 0x7E7, "0105"), ("vehicle", 0x7E8, "0105"), ("vehicle", 0x7E0, "0105AABBCCDDEEFF"),
    ("simulator", 0x6A0, "2701"), ("simulator", 0x7E0, "14FFFFFF"), ("bench", 0x123, "310101"),
]


def policy_vectors() -> list[dict]:
    out = []
    for target, tx, hexreq in POLICY_CASES:
        d = evaluate(Target(target), tx, bytes.fromhex(hexreq))
        out.append({"target": target, "tx_id": tx, "request": hexreq, "allowed": d.allowed, "level": d.level.value})
    return out


def control_vectors() -> list[dict]:
    """Policy v2 control decisions shared with Swift (ControlPolicy)."""
    from .control_policy import evaluate_control
    from .policy import Target

    parked = {"vehicle_speed": [0.0, "simulated"], "gear_position": [0, "simulated"], "epb_state": [1, "simulated"]}
    moving = {"vehicle_speed": [42.0, "simulated"], "gear_position": [3, "simulated"], "epb_state": [0, "simulated"]}
    real_unverified = {"vehicle_speed": [0.0, "unknown"], "gear_position": [0, "unknown"], "epb_state": [1, "unknown"]}
    cases = [
        ("eas_access", "simulator", parked, True, []),
        ("eas_access", "simulator", moving, True, []),
        ("eas_access", "simulator", parked, False, []),
        ("eas_access", "vehicle", real_unverified, True, []),
        ("eas_access", "bench", parked, True, []),
        ("windows_global_close", "simulator", parked, True, []),
        ("interior_light_toggle", "simulator", moving, True, []),
        ("ffbh_start", "simulator", parked, True, []),
        ("ffbh_start", "simulator", parked, True, ["outdoors"]),
        ("ffbh_stop", "vehicle", {}, True, []),
        ("eas_hold_at_speed", "simulator", moving, True, []),
        ("eas_auto_access_on_park", "simulator", parked, True, []),
        ("does_not_exist", "simulator", parked, True, []),
    ]
    out = []
    for cid, target, state, confirmed, conf in cases:
        st = {k: (v[0], v[1]) for k, v in state.items()}
        d = evaluate_control(cid, Target(target), st, confirmed, frozenset(conf))
        out.append({"control": cid, "target": target, "state": state, "confirmed": confirmed, "confirmations": conf,
                    "allowed": d.allowed, "reason": d.reason, "failed": len(d.failed)})
    return out


def control_frame_vectors() -> list[dict]:
    """Policy v2 frame checks shared with Swift (ControlPolicy.checkFrame)."""
    from .control_policy import check_frame

    base = {"bus": "MS", "can_id": "0x123", "data": "01", "repeat": 1, "interval_ms": 50}
    clean = dict(base, counter_or_checksum=False, other_sender=False)
    cases = [
        (None, False),
        (base, False),
        (base, True),
        (dict(base, counter_or_checksum=True, other_sender=False), True),
        (dict(base, counter_or_checksum=False), True),
        (dict(base, counter_or_checksum=False, other_sender=True), True),
        (clean, True),
        (dict(clean, can_id="0x7E0"), True),
        (dict(clean, can_id="0x18DAF110"), True),
        (dict(clean, data="00" * 9), True),
        (dict(clean, bus="LIN"), True),
        (dict(clean, repeat=11), True),
        (dict(clean, repeat=3, interval_ms=10), True),
    ]
    return [{"frame": f, "real": r, "reason": check_frame(f, real=r)} for f, r in cases]


def write_all() -> list[Path]:
    SPEC_DIR.mkdir(parents=True, exist_ok=True)
    lv, pv = link_vectors(), policy_vectors()
    p1 = SPEC_DIR / "dcx_link_v1.json"
    p1.write_text(json.dumps(lv, indent=1), encoding="utf-8")
    p2 = SPEC_DIR / "policy_v1.json"
    p2.write_text(json.dumps(pv, indent=1), encoding="utf-8")
    p_ctl = SPEC_DIR / "control_policy_v2.json"
    p_ctl.write_text(json.dumps(control_vectors(), ensure_ascii=False, indent=1), encoding="utf-8")
    p_frm = SPEC_DIR / "control_frames_v2.json"
    p_frm.write_text(json.dumps(control_frame_vectors(), ensure_ascii=False, indent=1), encoding="utf-8")
    written = [p1, p2]
    if FW_DIR.exists():
        written.append(_write_c_header(lv, pv))
    return written


def _c_bytes(hexstr: str) -> str:
    b = bytes.fromhex(hexstr)
    return "{" + ", ".join(f"0x{x:02X}" for x in b) + "}" if b else "{0}"


def _write_c_header(lv: dict, pv: list[dict]) -> Path:
    lines = ["/* AUTO-GENERATED by `python -m dcxlab vectors`. Do not edit. */", "#pragma once",
             "#include <stdint.h>", "#include <stdbool.h>", "#include <stddef.h>", ""]
    lines.append("typedef struct { const uint8_t *in; size_t len; uint16_t crc; } crc_vec_t;")
    for i, c in enumerate(lv["crc16"]):
        lines.append(f"static const uint8_t crc_in_{i}[] = {_c_bytes(c['input'])};")
    lines.append("static const crc_vec_t CRC_VECTORS[] = {")
    for i, c in enumerate(lv["crc16"]):
        lines.append(f"  {{crc_in_{i}, {len(bytes.fromhex(c['input']))}, 0x{c['crc']:04X}}},")
    lines.append("};")
    lines.append("typedef struct { uint8_t type; uint8_t flags; uint16_t seq; uint32_t ts; const uint8_t *payload; "
                 "size_t payload_len; const uint8_t *encoded; size_t encoded_len; } frame_vec_t;")
    for i, f in enumerate(lv["frames"]):
        lines.append(f"static const uint8_t fr_p_{i}[] = {_c_bytes(f['payload'])};")
        lines.append(f"static const uint8_t fr_e_{i}[] = {_c_bytes(f['encoded'])};")
    lines.append("static const frame_vec_t FRAME_VECTORS[] = {")
    for i, f in enumerate(lv["frames"]):
        lines.append(f"  {{0x{f['type']:02X}, 0x{f['flags']:02X}, {f['seq']}, {f['timestamp_ms']}u, fr_p_{i}, "
                     f"{len(bytes.fromhex(f['payload']))}, fr_e_{i}, {len(bytes.fromhex(f['encoded']))}}},")
    lines.append("};")
    a = lv["auth"][0]
    lines.append(f"static const uint8_t AUTH_PSK[] = {_c_bytes(a['psk'])};")
    lines.append(f"static const uint8_t AUTH_CN[] = {_c_bytes(a['client_nonce'])};")
    lines.append(f"static const uint8_t AUTH_GN[] = {_c_bytes(a['gw_nonce'])};")
    lines.append(f"static const uint8_t AUTH_MAC[] = {_c_bytes(a['mac'])};")
    lines.append("typedef struct { uint32_t tx_id; const uint8_t *req; size_t len; bool allowed; } policy_vec_t;")
    vehicle = [p for p in pv if p["target"] == "vehicle"]
    for i, p in enumerate(vehicle):
        lines.append(f"static const uint8_t pol_{i}[] = {_c_bytes(p['request'])};")
    lines.append("static const policy_vec_t POLICY_VECTORS[] = {")
    for i, p in enumerate(vehicle):
        lines.append(f"  {{0x{p['tx_id']:03X}, pol_{i}, {len(bytes.fromhex(p['request']))}, "
                     f"{'true' if p['allowed'] else 'false'}}},")
    lines.append("};")
    # fragmentation vectors
    lines.append("typedef struct { uint8_t type; uint16_t seq; uint32_t ts; const uint8_t *payload; size_t payload_len; "
                 "size_t max_payload; size_t n_frags; const uint8_t *const *frags; const size_t *frag_lens; } frag_vec_t;")
    for i, fv in enumerate(lv["fragmentation"]):
        lines.append(f"static const uint8_t fg_p_{i}[] = {_c_bytes(fv['payload'])};")
        for j, fr in enumerate(fv["fragments"]):
            lines.append(f"static const uint8_t fg_{i}_{j}[] = {_c_bytes(fr)};")
        lines.append(f"static const uint8_t *const fg_list_{i}[] = {{" +
                     ", ".join(f"fg_{i}_{j}" for j in range(len(fv["fragments"]))) + "};")
        lines.append(f"static const size_t fg_lens_{i}[] = {{" +
                     ", ".join(str(len(bytes.fromhex(fr))) for fr in fv["fragments"]) + "};")
    lines.append("static const frag_vec_t FRAG_VECTORS[] = {")
    for i, fv in enumerate(lv["fragmentation"]):
        lines.append(f"  {{0x{fv['type']:02X}, {fv['seq']}, {fv['timestamp_ms']}u, fg_p_{i}, "
                     f"{len(bytes.fromhex(fv['payload']))}, {fv['max_payload']}, {len(fv['fragments'])}, "
                     f"fg_list_{i}, fg_lens_{i}}},")
    lines.append("};")
    # payload codec vectors
    pl = {x["kind"]: x for x in lv["payloads"]}
    ha = pl["hello_ack"]
    lines.append(f"static const uint32_t HELLO_ACK_CAPS = 0x{ha['caps']:X}u;")
    lines.append(f"static const uint8_t HELLO_ACK_NONCE[] = {_c_bytes(ha['gw_nonce'])};")
    lines.append(f"static const uint8_t HELLO_ACK_MODE = {ha['mode']};")
    lines.append(f'static const char HELLO_ACK_FW[] = "{ha["firmware"]}";')
    lines.append(f"static const uint8_t HELLO_ACK_ENCODED[] = {_c_bytes(ha['encoded'])};")
    dr = pl["diag_response"]
    lines.append(f"static const uint16_t DIAG_RESP_CORR = {dr['corr']};")
    lines.append(f"static const uint8_t DIAG_RESP_STATUS = {dr['status']};")
    lines.append(f"static const uint32_t DIAG_RESP_RX = 0x{dr['rx_id']:X}u;")
    lines.append(f"static const uint8_t DIAG_RESP_DATA[] = {_c_bytes(dr['response'])};")
    lines.append(f"static const uint8_t DIAG_RESP_ENCODED[] = {_c_bytes(dr['encoded'])};")
    cf = pl["can_frames"]
    lines.append("typedef struct { uint32_t ts_us; uint32_t id; bool ext; uint8_t bus; const uint8_t *data; "
                 "uint8_t dlc; } can_rec_vec_t;")
    for i, r in enumerate(cf["records"]):
        lines.append(f"static const uint8_t cr_{i}[] = {_c_bytes(r['data'])};")
    lines.append("static const can_rec_vec_t CAN_RECORDS[] = {")
    for i, r in enumerate(cf["records"]):
        lines.append(f"  {{{r['ts_us']}u, 0x{r['id']:X}u, {'true' if r['extended'] else 'false'}, {r['bus']}, "
                     f"cr_{i}, {len(bytes.fromhex(r['data']))}}},")
    lines.append("};")
    lines.append(f"static const uint8_t CAN_FRAMES_ENCODED[] = {_c_bytes(cf['encoded'])};")
    path = FW_DIR / "test_vectors.h"
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return path
