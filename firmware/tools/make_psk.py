#!/usr/bin/env python3
"""Generate a gateway pre-shared key (PSK) and an NVS CSV for the "dcxkeys" partition.

Usage:
    python3 firmware/tools/make_psk.py [--out firmware/tools/out]

Then flash it (ESP-IDF environment active, gateway on USB):
    python $IDF_PATH/components/nvs_flash/nvs_partition_generator/nvs_partition_gen.py \
        generate firmware/tools/out/dcxkeys.csv firmware/tools/out/dcxkeys.bin 0x3000
    python $IDF_PATH/components/partition_table/parttool.py --port <PORT> \
        write_partition --partition-name=dcxkeys --input firmware/tools/out/dcxkeys.bin

Enter the printed hex key in the app under Mer -> Innstillinger -> Gateway-nøkkel (PSK).
Delete the out/ folder afterwards: it contains the key in clear text.
"""
from __future__ import annotations

import argparse
import secrets
from pathlib import Path


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path, default=Path(__file__).resolve().parent / "out")
    args = parser.parse_args()
    key = secrets.token_bytes(32)
    args.out.mkdir(parents=True, exist_ok=True)
    csv = args.out / "dcxkeys.csv"
    csv.write_text(f"key,type,encoding,value\ndcx,namespace,,\npsk,data,hex2bin,{key.hex()}\n", encoding="utf-8")
    csv.chmod(0o600)
    print(f"Skrev {csv}")
    print("PSK for appen (hold hemmelig):")
    print(key.hex().upper())
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
