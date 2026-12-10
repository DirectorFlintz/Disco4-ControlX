---
name: dcx-safety-review
description: Review a DCX change for vehicle safety before it is merged — policy, anything that can put bytes on a CAN bus, BLE/auth, firmware power behaviour, AI output handling, and how uncertain data is labelled. Use on any diff that touches policy, transport, gateway, firmware, ISO-TP, diagnostics, AI mechanic or the data files, and before any step that involves the real vehicle.
---

# DCX safety review

Read `docs/sikkerhetspolicy.md` first. Then check the diff against each item and report findings as `path:line — problem — fix`.

## 1. Nothing new reaches the vehicle

- Every request path to a vehicle goes through `policy.evaluate` (Python), `dcx_policy_evaluate` (C) or `DiagnosticPolicy` (Swift) with the vehicle target. Look for new code that builds CAN frames or ISO-TP requests and skips it.
- Vehicle policy stays default deny: L1 OBD modes 01 02 03 06 07 09 0A, L2 reads (22 with at most 8 DIDs on verified IDs, 19 subfunctions 01 02 03 04 06 0A, 3E, default session). L3 and everything else stay blocked: 04, 08, 10 02/03/4x, 11, 14, 27, 28, 2C, 2E, 2F, 31, 34–37, 3D, 85, 87.
- The three implementations must agree: `spec/test-vectors/policy_v1.json` passes in Python, C and Swift.
- Bench and simulator targets are never the default and are visibly marked.

## 1b. Controls (policy v2)

- Controls only send recorded driver-request frames from `data/control_catalog.json` through `ControlPolicy.evaluate` / `control_policy.evaluate_control`. No UDS 2E/2F, no OBD 08, nothing in 0x700–0x7FF.
- No control gets a `vehicle_frame` or `vehicle_verified` status without a logged experiment with before/after capture and readback.
- A `vehicle_frame` must record `counter_or_checksum: false` and `other_sender: false`. Missing or true blocks sending to vehicle and bench (`check_frame(real=True)` / `checkFrame(real: true)`).
- Never send chassis signals (speed, acceleration, steering angle, gear, EPB). `vehicle_candidates` from sibling platforms stay hypotheses and are never decoded or sent.
- Simulator IDs stay in 0x6A0–0x6F3, clear of published JLR IDs (`test_simulator_ids_avoid_known_jlr_ids`).
- Preconditions on the vehicle trust only `verified` signals. Simulated values never count for the vehicle.
- Refused list stays: holding EAS height above the car's speed limits, direct actuator I/O, free writes/CCF, locks/keys/immobiliser, airbags/brakes/steering.
- `spec/test-vectors/control_policy_v2.json`, `control_frames_v2.json` and `signal_decode.json` pass in Python, C and Swift.
- The app never sends raw bytes for a control to the gateway, only a catalog key (CONTROL_REQUEST 0x60).
- The gateway's `dcx_control_catalog.c` is generated from `data/*.json` (`python3 -m dcxlab vectors`); `lab/tests/test_control_gateway.py` fails if it is stale.
- The gateway judges preconditions only from its own bus measurements newer than 1000 ms, accepts each `confirm` once, sends controls only on HS-CAN in DIAG_READ, and never on an idle bus.

## 2. Gateway and firmware

- CAN controllers start listen-only. Only an authenticated client in DIAG_READ switches HS-CAN to normal mode, and disconnect returns to PASSIVE.
- No transmit when the bus has been idle (vehicle asleep).
- PSK is never logged, never committed, and bench fallback keys only exist in bench builds.
- Power changes keep the park thresholds and do not enable deep sleep by default.

## 3. AI

- `lab/dcxlab/ai` and `DCXCore/AI` import no transport. `lab/tests/test_ai.py` enforces this for Python.
- Model output is display-only. No code path turns model text into a request. Byte sequences in answers are flagged with `policy_scan`.
- The VIN is not sent to the model unless the user turned on sharing.
- The model is told to answer only from cited sources and to refuse write/security procedures.

## 4. Data honesty

- New values carry a verification level and sources. Nothing undocumented is shown as `standard`, `documented` or `verified`.
- UI shows the verification badge next to non-standard values.

## 5. Electrical (when hardware is involved)

- No ESP32 pin on a CAN wire without an automotive transceiver and ESD protection. No termination resistor on the vehicle side.
- No permanent installation before rest current, wake-up and protection are measured.

Finish with a verdict: `OK`, `OK with fixes` or `BLOCK`, and list the tests that were run.
