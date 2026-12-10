"""Generate cross-language test vectors (Python is the reference implementation)."""
from __future__ import annotations

import json
from pathlib import Path

from . import link
from .link import DiagRequest, DiagResponse, Frame, HelloAck, MsgType, Status
from .policy import Target, evaluate

SPEC_DIR = Path(__file__).resolve().parents[2] / "spec" / "test-vectors"
FW_DIR = Path(__file__).resolve().parents[2] / "firmware" / "host-tests"
CORE_DIR = Path(__file__).resolve().parents[2] / "firmware" / "dcx-gateway" / "components" / "dcx_core"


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
    creq = link.ControlRequest(513, 70000, int(link.Confirm.OUTDOORS), "eas_auto_access_on_park")
    v["payloads"].append({"kind": "control_request", "encoded": creq.encode().hex(), "corr": creq.corr,
                          "confirm": creq.confirm, "confirmations": creq.confirmations,
                          "control_id": creq.control_id})
    for res in (link.ControlResult(513, int(link.ControlStatus.SENT), 1000, "sendt"),
                link.ControlResult(7, int(link.ControlStatus.PRECONDITION_FAILED), link.READBACK_UNKNOWN,
                                   "forutsetning ikke oppfylt: vehicle_speed er ikke målt")):
        v["payloads"].append({"kind": "control_result", "encoded": res.encode().hex(), "corr": res.corr,
                              "status": res.status, "readback": res.readback, "message": res.message})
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
    no_speed = {"gear_position": [0, "simulated"], "epb_state": [1, "simulated"]}
    hypothesis = {"vehicle_speed": [0.0, "hypothesis"]}
    probable = {"vehicle_speed": [0.3, "probable"]}
    cases = [
        ("eas_access", "simulator", parked, True, []),
        ("eas_auto_access_on_park", "vehicle", parked, True, []),
        ("eas_hold_at_speed", "vehicle", parked, True, []),
        ("eas_level", "vehicle", parked, True, []),
        ("eas_level", "bench", parked, True, []),
        ("windows_global_open", "simulator", no_speed, True, []),
        ("eas_access", "simulator", hypothesis, False, []),
        ("eas_access", "simulator", probable, True, []),
        ("ffbh_start", "simulator", no_speed, True, []),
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
                    "allowed": d.allowed, "reason": d.reason, "failed": len(d.failed),
                    "failed_reasons": list(d.failed)})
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
    p_sig = SPEC_DIR / "signal_decode.json"
    p_sig.write_text(json.dumps(signal_decode_vectors(), ensure_ascii=False, indent=1), encoding="utf-8")
    written = [p1, p2, p_ctl, p_frm, p_sig]
    if FW_DIR.exists():
        written.append(_write_c_header(lv, pv))
        written.extend(write_control_catalog_c())
    return written


SIGNAL_DECODE_LAYOUTS = [
    {"bus": "HS", "can_id": "0x100", "byte": 0, "bit": 0, "length": 16, "byte_order": "big", "signed": False,
     "scale": 0.01, "offset": 0},
    {"bus": "HS", "can_id": "0x100", "byte": 2, "bit": 4, "length": 4, "byte_order": "big", "signed": False,
     "scale": 1, "offset": 0},
    {"bus": "MS", "can_id": "0x200", "byte": 1, "bit": 3, "length": 12, "byte_order": "little", "signed": True,
     "scale": 0.5, "offset": -40},
    {"bus": "HS", "can_id": "0x300", "byte": 6, "bit": 0, "length": 24, "byte_order": "big", "signed": False,
     "scale": 1, "offset": 0},
]


def signal_decode_vectors() -> list[dict]:
    """Bit-level signal decoding (signals.Layout) shared with C (dcx_signal_decode)."""
    from .signals import Layout, catalog

    layouts = list(SIGNAL_DECODE_LAYOUTS)
    for sid in ("vehicle_speed", "gear_position", "epb_state", "engine_rpm", "eas_height_mode"):
        lay = catalog()[sid].layout("simulator")
        layouts.append({"bus": lay.bus, "can_id": f"0x{lay.can_id:03X}", "byte": lay.byte, "bit": lay.bit,
                        "length": lay.length, "byte_order": lay.byte_order, "signed": lay.signed,
                        "scale": lay.scale, "offset": lay.offset})
    datas = ["0000000000000000", "1068FF00A5C3B2F1", "FFFFFFFFFFFFFFFF", "0102", "8000F00F0F7E0080"]
    out = []
    for d in layouts:
        lay = Layout.from_json(d)
        for h in datas:
            out.append({"layout": d, "data": h, "value": lay.decode(bytes.fromhex(h))})
    return out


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
    pl["control_results"] = [x for x in lv["payloads"] if x["kind"] == "control_result"]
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
    lines.extend(_c_control_vectors(pl))
    path = FW_DIR / "test_vectors.h"
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return path


# ---------------------------------------------------------------------- policy v2 in C

def _c_str(text: str | None) -> str:
    """C string literal; non-ASCII as octal escapes (never greedy like \\x)."""
    if text is None:
        return "NULL"
    out = []
    for b in text.encode("utf-8"):
        if 0x20 <= b < 0x7F and b not in (0x22, 0x5C, 0x3F):
            out.append(chr(b))
        else:
            out.append(f"\\{b:03o}")
    return '"' + "".join(out) + '"'


def _c_bus(bus: str | None) -> str:
    return {"HS": "DCX_CAN_HS", "MS": "DCX_CAN_MS"}.get(bus, "DCX_CAN_OTHER")


def _c_fact(value: bool | None) -> str:
    return "DCX_FACT_UNKNOWN" if value is None else ("DCX_FACT_YES" if value else "DCX_FACT_NO")


def _c_frame_init(frame: dict, data_name: str) -> str:
    data = bytes.fromhex(frame["data"])
    return (f"{{{_c_bus(frame.get('bus'))}, 0x{int(frame['can_id'], 16):X}u, {data_name}, {len(data)}, "
            f"{frame.get('repeat', 1)}, {frame.get('interval_ms', 0)}, "
            f"{_c_fact(frame.get('counter_or_checksum'))}, {_c_fact(frame.get('other_sender'))}}}")


def _c_control_vectors(pl: dict) -> list[str]:
    lines = ["", "/* ---- policy v2 (control_policy_v2.json, control_frames_v2.json, signal_decode.json) ---- */"]
    lines.append("typedef struct { const char *signal; double value; const char *verification; } ctl_state_vec_t;")
    lines.append("typedef struct { const char *control; const char *target; const ctl_state_vec_t *state; size_t n_state; "
                 "bool confirmed; uint8_t confirmations; bool allowed; const char *reason; size_t n_failed; "
                 "const char *const *failed; } ctl_vec_t;")
    cv = control_vectors()
    for i, c in enumerate(cv):
        entries = [f"{{{_c_str(k)}, {float(v[0])!r}, {_c_str(v[1])}}}" for k, v in c["state"].items()]
        lines.append(f"static const ctl_state_vec_t ctl_st_{i}[] = {{{', '.join(entries) or '{NULL, 0.0, NULL}'}}};")
        lines.append(f"static const char *const ctl_fail_{i}[] = {{{', '.join(_c_str(f) for f in c['failed_reasons']) or 'NULL'}}};")
    lines.append("static const ctl_vec_t CONTROL_VECTORS[] = {")
    for i, c in enumerate(cv):
        mask = 1 if "outdoors" in c["confirmations"] else 0
        lines.append(f"  {{{_c_str(c['control'])}, {_c_str(c['target'])}, ctl_st_{i}, {len(c['state'])}, "
                     f"{'true' if c['confirmed'] else 'false'}, {mask}, {'true' if c['allowed'] else 'false'}, "
                     f"{_c_str(c['reason'])}, {len(c['failed_reasons'])}, ctl_fail_{i}}},")
    lines.append("};")
    lines.append("typedef struct { bool has_frame; uint8_t bus; uint32_t can_id; const uint8_t *data; uint8_t len; "
                 "uint8_t repeat; uint16_t interval_ms; int8_t counter; int8_t other; bool real; const char *reason; } frm_vec_t;")
    fv = control_frame_vectors()
    for i, f in enumerate(fv):
        if f["frame"]:
            lines.append(f"static const uint8_t frm_d_{i}[] = {_c_bytes(f['frame']['data'])};")
    lines.append("static const frm_vec_t FRAME_CHECK_VECTORS[] = {")
    for i, f in enumerate(fv):
        fr = f["frame"]
        if fr is None:
            lines.append(f"  {{false, 0, 0, NULL, 0, 0, 0, 0, 0, {'true' if f['real'] else 'false'}, {_c_str(f['reason'])}}},")
            continue
        inner = _c_frame_init(fr, f"frm_d_{i}")[1:-1]
        lines.append(f"  {{true, {inner}, {'true' if f['real'] else 'false'}, {_c_str(f['reason'])}}},")
    lines.append("};")
    lines.append("typedef struct { uint8_t bus; uint32_t can_id; uint8_t byte; uint8_t bit; uint8_t length; bool little; "
                 "bool is_signed; double scale; double offset; const uint8_t *data; uint8_t dlc; bool ok; double value; } sig_vec_t;")
    sv = signal_decode_vectors()
    for i, v in enumerate(sv):
        lines.append(f"static const uint8_t sig_d_{i}[] = {_c_bytes(v['data'])};")
    lines.append("static const sig_vec_t SIGNAL_VECTORS[] = {")
    for i, v in enumerate(sv):
        lay = v["layout"]
        ok = v["value"] is not None
        lines.append(f"  {{{_c_bus(lay['bus'])}, 0x{int(lay['can_id'], 16):X}u, {lay['byte']}, {lay.get('bit', 0)}, "
                     f"{lay['length']}, {'true' if lay.get('byte_order') == 'little' else 'false'}, "
                     f"{'true' if lay.get('signed') else 'false'}, {float(lay.get('scale', 1))!r}, "
                     f"{float(lay.get('offset', 0))!r}, sig_d_{i}, {len(bytes.fromhex(v['data']))}, "
                     f"{'true' if ok else 'false'}, {float(v['value']) if ok else 0.0!r}}},")
    lines.append("};")
    req = pl["control_request"]
    lines.append(f"static const uint8_t CTL_REQ_ENCODED[] = {_c_bytes(req['encoded'])};")
    lines.append(f"static const uint16_t CTL_REQ_CORR = {req['corr']};")
    lines.append(f"static const uint32_t CTL_REQ_CONFIRM = {req['confirm']}u;")
    lines.append(f"static const uint8_t CTL_REQ_CONFIRMATIONS = {req['confirmations']};")
    lines.append(f"static const char CTL_REQ_ID[] = {_c_str(req['control_id'])};")
    lines.append("typedef struct { uint16_t corr; uint8_t status; int32_t readback; const char *message; "
                 "const uint8_t *encoded; size_t len; } ctl_res_vec_t;")
    results = pl["control_results"]
    for i, r in enumerate(results):
        lines.append(f"static const uint8_t ctl_res_{i}[] = {_c_bytes(r['encoded'])};")
    lines.append("static const ctl_res_vec_t CONTROL_RESULT_VECTORS[] = {")
    for i, r in enumerate(results):
        rb = "INT32_MIN" if r["readback"] == -(2**31) else str(r["readback"])
        lines.append(f"  {{{r['corr']}, {r['status']}, {rb}, {_c_str(r['message'])}, ctl_res_{i}, "
                     f"{len(bytes.fromhex(r['encoded']))}}},")
    lines.append("};")
    return lines


def _signal_ids() -> list[str]:
    from .control_policy import PRECONDITION_SIGNALS, controls
    from .signals import catalog

    ids = list(dict.fromkeys(PRECONDITION_SIGNALS.values()))
    ids += sorted({c["readback"] for c in controls().values() if c.get("readback")} - set(ids))
    missing = [i for i in ids if i not in catalog()]
    if missing:
        raise ValueError(f"signals not in signal_catalog.json: {missing}")
    return ids


VERIFICATION_C = {"unknown": "DCX_VER_UNKNOWN", "hypothesis": "DCX_VER_HYPOTHESIS", "probable": "DCX_VER_PROBABLE",
                  "verified": "DCX_VER_VERIFIED", "documented": "DCX_VER_DOCUMENTED", "standard": "DCX_VER_STANDARD",
                  "simulated": "DCX_VER_SIMULATED"}


def control_catalog_c() -> tuple[str, str]:
    """(header, source) of the gateway's compiled-in copy of the control and signal catalogs."""
    from .control_policy import PRECONDITION_SIGNALS, STATUS_RANK, control_catalog
    from .signals import catalog

    cat = control_catalog()
    sig_ids = _signal_ids()
    banner = "/* AUTO-GENERATED by `python -m dcxlab vectors` from data/control_catalog.json and\n" \
             " * data/signal_catalog.json. Do not edit: change the JSON and regenerate. */"
    h = [banner, "#pragma once", "",
         f"#define DCX_CONTROL_COUNT {len(cat['controls'])}",
         f"#define DCX_REFUSED_COUNT {len(cat['refused'])}",
         f"#define DCX_SIGNAL_COUNT {len(sig_ids)}", "",
         "/* Signals the gateway decodes: precondition signals first, then readback signals. */",
         "typedef enum {"]
    for i, sid in enumerate(sig_ids):
        h.append(f"    DCX_SIG_{sid.upper()} = {i},")
    h.append("} dcx_signal_id_t;")
    c = [banner, '#include "dcx_control.h"', "", "#include <stddef.h>", ""]
    # signal layouts
    for sid in sig_ids:
        sig = catalog()[sid]
        for prof in ("simulator", "vehicle"):
            lay = sig.layout(prof)
            if lay is None:
                continue
            c.append(f"static const dcx_signal_layout_t lay_{prof}_{sid} = {{{_c_bus(lay.bus)}, 0x{lay.can_id:X}u, "
                     f"{lay.byte}, {lay.bit}, {lay.length}, {'true' if lay.byte_order == 'little' else 'false'}, "
                     f"{'true' if lay.signed else 'false'}, {float(lay.scale)!r}, {float(lay.offset)!r}}};")
    c.append("const dcx_signal_def_t DCX_SIGNALS[DCX_SIGNAL_COUNT] = {")
    for sid in sig_ids:
        sig = catalog()[sid]
        sim = f"&lay_simulator_{sid}" if sig.layout("simulator") else "NULL"
        veh = f"&lay_vehicle_{sid}" if sig.layout("vehicle") else "NULL"
        c.append(f"    {{{_c_str(sid)}, {sim}, {veh}, {VERIFICATION_C[sig.vehicle_verification]}}},")
    c.append("};")
    c.append("")
    # controls
    for i, ctl in enumerate(cat["controls"]):
        for kind in ("simulator_frame", "vehicle_frame"):
            fr = ctl.get(kind)
            if fr:
                c.append(f"static const uint8_t {kind}_{i}_data[] = {_c_bytes(fr['data'])};")
                c.append(f"static const dcx_control_frame_t {kind}_{i} = {_c_frame_init(fr, f'{kind}_{i}_data')};")
        for name in ctl["preconditions"]:
            if name != "outdoors_confirmed" and name not in PRECONDITION_SIGNALS:
                raise ValueError(f"{ctl['id']}: unknown precondition {name}")
        pre = ", ".join(_c_str(n) for n in ctl["preconditions"]) or "NULL"
        c.append(f"static const char *const pre_{i}[] = {{{pre}}};")
    c.append("const dcx_control_def_t DCX_CONTROLS[DCX_CONTROL_COUNT] = {")
    for i, ctl in enumerate(cat["controls"]):
        rb = ctl.get("readback")
        rb_c = f"DCX_SIG_{rb.upper()}" if rb else "-1"
        sim = f"&simulator_frame_{i}" if ctl.get("simulator_frame") else "NULL"
        veh = f"&vehicle_frame_{i}" if ctl.get("vehicle_frame") else "NULL"
        c.append(f"    {{{_c_str(ctl['id'])}, {_c_str(ctl.get('kind', 'action'))}, {_c_str(ctl['method'])}, "
                 f"{_c_str(ctl['status'])}, {STATUS_RANK.get(ctl['status'], 0)}, pre_{i}, {len(ctl['preconditions'])}, "
                 f"{rb_c}, {sim}, {veh}}},")
    c.append("};")
    c.append("const char *const DCX_REFUSED_CONTROLS[DCX_REFUSED_COUNT] = {")
    c.append("    " + ", ".join(_c_str(r["id"]) for r in cat["refused"]) + ",")
    c.append("};")
    return "\n".join(h) + "\n", "\n".join(c) + "\n"


def write_control_catalog_c() -> list[Path]:
    header, source = control_catalog_c()
    ph = CORE_DIR / "include" / "dcx_control_catalog.h"
    ps = CORE_DIR / "src" / "dcx_control_catalog.c"
    ph.write_text(header, encoding="utf-8")
    ps.write_text(source, encoding="utf-8")
    return [ph, ps]
