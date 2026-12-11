"""CLI: python -m dcxlab <command>   (run from the lab/ directory)."""
from __future__ import annotations

import argparse
import json
import sys


def cmd_demo(args) -> int:
    from . import obd, uds
    from .diag_client import DiagClient
    from .ecu_sim import StateNode, build_vehicle
    from .vbus import VirtualBus

    bus = VirtualBus()
    state, ecus = build_vehicle()
    bus.attach(StateNode(state))
    for e in ecus:
        bus.attach(e)
    bus.run(args.seconds)
    tester = DiagClient()
    print("== SIMULERT Discovery 4 (alle verdier er syntetiske) ==")
    r = tester.request(bus, 0x7DF, range(0x7E8, 0x7F0), bytes([0x09, 0x02]))
    print("VIN (mode 09/02):", obd.decode_vin(r.response))
    for pid in (0x0C, 0x05, 0x42, 0x5E):
        r = tester.request(bus, 0x7E0, 0x7E8, bytes([0x01, pid]))
        p, value = obd.decode_mode01(r.response)
        d = obd.pid_catalog()[p]
        print(f"  {d.name_no:<28} {value:10.2f} {d.unit}")
    r = tester.request(bus, 0x7E0, 0x7E8, bytes([0x03]))
    print("OBD DTC (mode 03):", obd.decode_mode03(r.response))
    for e in ecus:
        r = tester.request(bus, e.req_id, e.resp_id, uds.read_dtc_by_status_request(0xFF))
        if r.ok and r.response[0] == 0x59:
            _m, dtcs = uds.parse_dtc_by_status(r.response)
            for d in dtcs:
                print(f"  {e.name:<4} {d.code}  status=0x{d.status:02X} {','.join(d.status_flags)}")
    return 0


def cmd_serve(args) -> int:
    from .gateway_emu import serve_tcp

    serve_tcp(args.host, args.port)
    return 0


def cmd_vectors(_args) -> int:
    from .vectors import write_all

    for p in write_all():
        print("skrev", p)
    return 0


def cmd_fuzz(args) -> int:
    from . import fuzz

    ok = True
    for name, fn in (("link", fuzz.fuzz_link_decoder), ("isotp", fuzz.fuzz_isotp), ("ecu", fuzz.fuzz_simulated_ecus)):
        rep = fn(args.iterations)
        ok &= rep.ok
        print(f"{name:6} iterasjoner={rep.iterations} krasj={len(rep.crashes)} {json.dumps(rep.stats)}")
        for c in rep.crashes[:5]:
            print("   ", c)
    return 0 if ok else 1


def cmd_bench(args) -> int:
    """slcan bridge to a real CANable on the bench. Listen-only unless --uds + --bench-ack."""
    from . import uds
    from .diag_client import DiagClient
    from .slcan import SlcanBus, open_serial

    if args.uds and not args.bench_ack:
        print("TX mot ekte modul krever --bench-ack (bekreft at CANable er på benk, ikke bil).",
              file=sys.stderr)
        return 2
    listen = not args.uds
    bus = SlcanBus(open_serial(args.port), bitrate=args.bitrate, listen_only=listen)
    bus.open()
    try:
        if listen:
            print(f"Listen-only på {args.port} @ {args.bitrate} bit/s i {args.seconds:g} s. "
                  f"CANable sender ingenting. Ctrl-C for å stoppe.")

            class Printer:
                name = "printer"

                def on_frame(self, frame, _bus) -> None:
                    print(frame.to_candump())

                def tick(self, _now, _bus) -> None:
                    pass

            bus.attach(Printer())
            bus.run(args.seconds)
            print(f"{len(bus.log)} rammer sett.")
            return 0
        print("!! BENK-TX AKTIV: CANable sender på bussen. Aldri koble denne til en bil. !!")
        tx = int(args.uds[0], 16)
        rx = int(args.uds[1], 16)
        payload = bytes.fromhex(args.uds[2].replace(" ", ""))
        r = DiagClient().request(bus, tx, rx, payload, timeout=args.timeout)
        if not r.ok or r.response is None:
            print(f"ingen svar / feil: {r.error}")
            return 1
        print(f"RX 0x{r.rx_id:X}: {r.response.hex().upper()}")
        if uds.is_negative(r.response):
            print("  negativ respons:", uds.describe_negative(r.response))
        return 0
    finally:
        bus.close()


def cmd_analyze(args) -> int:
    from . import analysis
    from .can import load_log

    frames = load_log(args.log)
    print(f"{len(frames)} rammer, busbelastning ~{analysis.bus_load_pct(frames):.1f} %")
    print(f"{'ID':>8} {'antall':>7} {'periode ms':>10} {'jitter':>7} DLC")
    for s in analysis.id_stats(frames):
        per = f"{s.period_ms:.1f}" if s.period_ms else "-"
        jit = f"{s.jitter_ms:.2f}" if s.jitter_ms else "-"
        print(f"{s.can_id:>8X} {s.count:>7} {per:>10} {jit:>7} {s.dlcs}")
        for h in analysis.detect_counters(frames, s.can_id) + analysis.detect_xor_checksum(frames, s.can_id):
            print(f"{'':>10}HYPOTESE {h.kind} @ {h.location} ({h.confidence:.0%}) {h.detail}")
    return 0


def cmd_capture(args) -> int:
    """Record synthetic broadcast traffic from the simulator to a candump log."""
    from .ecu_sim import BroadcastGenerator, StateNode, VehicleState
    from .vbus import VirtualBus

    bus = VirtualBus()
    st = VehicleState()
    bus.attach(StateNode(st))
    bus.attach(BroadcastGenerator(st))
    bus.run(args.seconds)
    with open(args.out, "w", encoding="utf-8") as fh:
        fh.write("# SYNTETISK simulatorlogg - ikke data fra ekte bil\n")
        for f in bus.log:
            fh.write(f.to_candump("vcan0") + "\n")
    print(f"skrev {len(bus.log)} rammer til {args.out}")
    return 0


def cmd_discover(args) -> int:
    from .can import load_log
    from .discover import find_candidates

    frames = load_log(args.log)
    markers = [float(x) for x in args.markers.split(",") if x.strip()]
    print(f"{len(frames)} rammer, {len(markers)} markører. Alle kandidater er hypoteser.")
    for c in find_candidates(frames, markers, window_s=args.window):
        print("  " + c.describe())
    return 0


def cmd_kb(args) -> int:
    from .ai.kb import KnowledgeBase

    kb = KnowledgeBase.build()
    for hit in kb.search(args.query, k=args.k):
        print(f"[{hit.score:.2f}] {hit.source} :: {hit.title}\n    {hit.text[:220]}")
    return 0


def cmd_ask(args) -> int:
    from .ai.mechanic import Mechanic

    print(Mechanic.default().answer(args.question, use_llm=args.llm).render())
    return 0


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="dcxlab", description="Discovery Control X forskningslab")
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("demo", help="kjør diagnoseøkt mot simulert bil")
    p.add_argument("--seconds", type=float, default=30)
    p.set_defaults(fn=cmd_demo)
    p = sub.add_parser("serve", help="TCP gateway-emulator for iOS-appen i simulator")
    p.add_argument("--host", default="127.0.0.1")
    p.add_argument("--port", type=int, default=7070)
    p.set_defaults(fn=cmd_serve)
    sub.add_parser("vectors", help="generer testvektorer").set_defaults(fn=cmd_vectors)
    p = sub.add_parser("fuzz", help="fuzz egne parsere og simulator")
    p.add_argument("--iterations", type=int, default=20000)
    p.set_defaults(fn=cmd_fuzz)
    p = sub.add_parser("analyze", help="analyser CAN-logg (candump/SavvyCAN/jsonl)")
    p.add_argument("log")
    p.set_defaults(fn=cmd_analyze)
    p = sub.add_parser("capture", help="lag syntetisk CAN-logg fra simulator")
    p.add_argument("--seconds", type=float, default=10)
    p.add_argument("--out", default="sim_capture.log")
    p.set_defaults(fn=cmd_capture)
    p = sub.add_parser("bench", help="slcan-bro mot CANable på benk (ekte maskinvare)")
    p.add_argument("port", help="serieport, f.eks. /dev/tty.usbmodem1411")
    p.add_argument("--bitrate", type=int, default=500000, help="500000 = HS-CAN, 125000 = MS-CAN")
    p.add_argument("--seconds", type=float, default=10, help="varighet for listen-only dump")
    p.add_argument("--uds", nargs=3, metavar=("TXID", "RXID", "HEX"),
                   help="send én forespørsel og vis svaret, f.eks. --uds 7E0 7E8 2EF1900102")
    p.add_argument("--timeout", type=float, default=1.0)
    p.add_argument("--bench-ack", action="store_true", dest="bench_ack",
                   help="bekreft at CANable er på benk, ikke bil (kreves for TX)")
    p.set_defaults(fn=cmd_bench)
    p = sub.add_parser("discover", help="finn CAN-biter som endrer seg ved markerte handlinger")
    p.add_argument("log")
    p.add_argument("--markers", required=True, help="tidspunkter (s) for handlingene, kommaseparert")
    p.add_argument("--window", type=float, default=1.0)
    p.set_defaults(fn=cmd_discover)
    p = sub.add_parser("kb", help="søk i kunnskapsbasen")
    p.add_argument("query")
    p.add_argument("-k", type=int, default=5)
    p.set_defaults(fn=cmd_kb)
    p = sub.add_parser("ask", help="spør AI-mekanikeren")
    p.add_argument("question")
    p.add_argument("--llm", action="store_true", help="bruk Claude API hvis ANTHROPIC_API_KEY er satt")
    p.set_defaults(fn=cmd_ask)
    args = ap.parse_args(argv)
    return args.fn(args)


if __name__ == "__main__":
    sys.exit(main())
