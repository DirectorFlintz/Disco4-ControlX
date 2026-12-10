---
name: dcx-can-lab
description: Run and extend the DCX isolated lab — virtual CAN bus, simulated D4 ECUs, gateway emulator, replay, passive log analysis, fuzzing of our own parsers — and the firmware host tests. Use when testing protocol, ISO-TP, OBD/UDS, policy or gateway changes, analysing a CAN capture, adding a simulated ECU, or connecting the iOS app to the emulator.
---

# DCX CAN lab

Everything here runs on the Mac. Nothing touches a vehicle.

## Commands (from `lab/`)

```bash
python3 -m dcxlab demo --seconds 10          # diagnostic session against the simulated car
python3 -m dcxlab serve --port 7070          # TCP gateway emulator for the iOS app (app: Mer → Tilkobling → "Gateway-emulator (TCP)")
python3 -m dcxlab capture --seconds 10 --out sim.log
python3 -m dcxlab analyze sim.log            # id stats, counters, checksums (hypotheses only)
python3 -m dcxlab fuzz --iterations 20000    # fuzz OUR parsers and simulator, never a car
python3 -m dcxlab vectors                    # regenerate spec/test-vectors + firmware/host-tests/test_vectors.h
python3 -m dcxlab kb "P0087"                 # search the local knowledge base
python3 -m dcxlab ask "Hva betyr P2002?" [--llm]
python3 -m unittest discover -s tests
```

Other suites:

```bash
make -C firmware/host-tests                  # C core: CRC, framing, policy, ISO-TP, gateway (ASan/UBSan)
(. ~/esp/esp-idf/export.sh && cd firmware/dcx-gateway && idf.py build)   # ESP-IDF v6.1.1, esp32c6
cd ios/Packages/DCXKit && swift test         # Swift core and transport
```

## Rules

- A protocol or policy change is done only when Python, C and Swift agree. Change the Python reference first, run `python3 -m dcxlab vectors`, then make the C and Swift tests pass against the regenerated vectors.
- Simulated ECUs return synthetic values. Label them as simulated everywhere they appear.
- Analysis of unknown CAN IDs produces hypotheses (`hypothesis` level). Confirm with a repeatable experiment (`lab/dcxlab/experiments.py`) before anything is shown as a signal.
- Fuzz only `dcxlab` parsers, the simulator and the gateway emulator. Never point fuzzing, replay or injection at a real bus.
- Real captures belong in `lab/captures/` (git-ignored). Strip the VIN before sharing a capture.
