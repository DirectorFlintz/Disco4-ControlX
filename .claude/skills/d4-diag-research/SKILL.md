---
name: d4-diag-research
description: Research Land Rover Discovery 4 (L319, 2016, 3.0 TDV6) diagnostic facts — ECU addresses, buses, DIDs, DTC meanings, IIDTool/SDD feature coverage — and record them in the DCX data files with source and verification level. Use when adding or checking a module, ID, DID, fault code or feature in data/ecu_matrix.json, data/feature_matrix.json, data/dtc_generic.json, data/obd_pids.json or docs/research/.
---

# D4 diagnostic research

Goal: grow the DCX research database without ever presenting a guess as a fact.

## Verification levels (use exactly these)

| Level | Meaning | Minimum evidence |
|---|---|---|
| `standard` | Defined by SAE J1979 / J2012 / ISO 14229 | The standard, or a reliable public summary of it |
| `documented` | Written in a primary source for this platform | JLR document, GAP manual, wiring diagram, TSB |
| `verified` | Observed on the owner's vehicle | A saved log or experiment in `lab/experiments/` |
| `probable` | Consistent secondary sources, close relatives (D3, RRS, LR4 petrol) | Two independent sources, or one strong source for a sibling platform |
| `hypothesis` | Our own inference or a single forum post | State the reasoning |
| `unknown` | Nothing found | Say what was searched |

Never upgrade a level without new evidence. Data from another model year, engine or market stays `probable` at best and the note must name the difference.

## Workflow

1. State the question in one line (for example: "Which CAN ID pair does the air suspension module (RHC) use on D4 2016?").
2. Search primary sources first: GAP IIDTool manuals (L319-10 project code), JLR TOPIx/SDD extracts, L319 electrical diagrams, TSBs. Then forums (disco3.co.uk, rrsport.co.uk, lr4x4), GitHub projects (for example mwvolo/Land-Rover-LR4), and the OBD/UDS standards.
3. Record each fact in the matching data file with `verification`, `sources` (URLs) and a `notes` field that says what is uncertain. Keep Norwegian text in `*_no` and note fields; keep identifiers and standard names in English.
4. Regenerate derived files and run the checks:
   ```bash
   python3 scripts/build_matrices.py
   scripts/sync_shared.sh
   cd lab && python3 -m unittest discover -s tests
   ```
5. If the fact can be confirmed on the car with a read-only, policy-allowed request, write an experiment record (`lab/dcxlab/experiments.py`, environment `vehicle-read` or `vehicle-passive`) instead of marking it `verified`.

## Hard limits

- Do not guess ECU-specific commands, DIDs, routines or SecurityAccess mechanisms. If a source does not state it, the value is `unknown`.
- SecurityAccess algorithms, seed/key data, immobiliser, CCF write procedures and flashing are out of scope: document that a feature exists (as IIDTool/SDD do) with `dcx_support: documentation_only` or `never`, never how to perform it.
- Copy no copyrighted manual text. Summarise and link.
