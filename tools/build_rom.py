#!/usr/bin/env python3
"""Assemble the fixed 128 KiB IPO_Boot_Firmware ROM image.

Layout (physical 0xFFFE0000 .. 0xFFFFFFFF):
  - [0x00000 .. romstage_size) : 32-bit Flash-XIP romstage (phys 0xFFFE0000)
  - [0x10000 .. 0x1E000)       : 56 KiB blank flash slot (0xFF)
  - [0x1E000 .. 0x1FFF0)       : 8 KiB 16-bit bootblock init.bin (0xF000:0xE000..0xFFEF)
  - [0x1FFF0 .. 0x20000)       : 16 B hardware reset vector reset.bin (0xFFFFFFF0)
"""

import argparse
import os
import struct
import sys

ROM_SIZE = 131072  # 128 KiB (smallest power-of-2 size accepted by QEMU and flash chips)
ROM_PHYS_BASE = 0x100000000 - ROM_SIZE  # 0xFFFE0000
FW_OFFSET = ROM_SIZE - 65536            # 0x10000
INIT_OFFSET = ROM_SIZE - 8192           # 0x1E000
RESET_OFFSET = ROM_SIZE - 16            # 0x1FFF0


def main():
    parser = argparse.ArgumentParser(description="Build fixed 128 KiB IPO_Boot_Firmware binary image")
    parser.add_argument("init_bin", help="16-bit Bootblock init.bin")
    parser.add_argument("reset_bin", help="16-byte x86 reset.bin")
    parser.add_argument("output_rom", help="Output IPO_Boot_Firmware.bin path")
    parser.add_argument("--romstage", required=True, help="32-bit Flash-XIP romstage.bin")
    args = parser.parse_args()

    rom = bytearray(b"\xFF" * ROM_SIZE)

    if not os.path.isfile(args.romstage):
        print(f"ERROR: romstage binary '{args.romstage}' not found!", file=sys.stderr)
        sys.exit(1)
    with open(args.romstage, "rb") as f:
        rs_data = f.read()
    romstage_size = len(rs_data)
    if romstage_size > FW_OFFSET:
        print(f"ERROR: romstage ({romstage_size} bytes) exceeds 64 KiB slot before 0xFFFF0000 ({FW_OFFSET} bytes)!", file=sys.stderr)
        sys.exit(1)
    rom[0:romstage_size] = rs_data
    print(f"[build_rom] Placed 32-bit romstage: {args.romstage} ({romstage_size} bytes) at phys 0x{ROM_PHYS_BASE:08X}")

    if not os.path.isfile(args.init_bin):
        print(f"ERROR: Init binary '{args.init_bin}' not found!", file=sys.stderr)
        sys.exit(1)
    with open(args.init_bin, "rb") as f:
        init_data = bytearray(f.read())
    init_size = len(init_data)
    max_init_size = RESET_OFFSET - INIT_OFFSET
    if init_size > max_init_size:
        print(f"ERROR: Bootblock init ({init_size} bytes) overflows 8 KiB slot (max {max_init_size} bytes)!", file=sys.stderr)
        sys.exit(1)

    hdr_idx = init_data.find(b"IPORST\x00\x00")
    if hdr_idx < 0:
        print("ERROR: init.bin missing 'IPORST\\x00\\x00' patch header!", file=sys.stderr)
        sys.exit(1)
    if hdr_idx + 24 > len(init_data):
        print(f"ERROR: init.bin 'IPORST\\x00\\x00' header truncated at offset {hdr_idx} (len {len(init_data)})!", file=sys.stderr)
        sys.exit(1)
    struct.pack_into("<IIII", init_data, hdr_idx + 8, ROM_PHYS_BASE, romstage_size, 0, 0)

    rom[INIT_OFFSET:INIT_OFFSET + init_size] = init_data
    print(f"[build_rom] Placed bootblock: {args.init_bin} ({init_size} bytes) at offset 0x{INIT_OFFSET:08X}")

    if not os.path.isfile(args.reset_bin):
        print(f"ERROR: Reset binary '{args.reset_bin}' not found!", file=sys.stderr)
        sys.exit(1)
    with open(args.reset_bin, "rb") as f:
        reset_data = f.read()
    if len(reset_data) != 16:
        print(f"ERROR: reset.bin must be 16 bytes, got {len(reset_data)}!", file=sys.stderr)
        sys.exit(1)
    rom[RESET_OFFSET:RESET_OFFSET + 16] = reset_data
    print(f"[build_rom] Placed reset vector: {args.reset_bin} (16 bytes) at offset 0x{RESET_OFFSET:08X}")

    os.makedirs(os.path.dirname(os.path.abspath(args.output_rom)), exist_ok=True)
    with open(args.output_rom, "wb") as f:
        f.write(rom)

    print(f"[build_rom] ROM generated: {args.output_rom} ({len(rom)} B / {len(rom)/1024:.1f} KiB)")


if __name__ == "__main__":
    main()
