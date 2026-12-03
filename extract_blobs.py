#!/usr/bin/env python3
"""Re-extract the R8500 proprietary Broadcom blobs from cooluc's final .chk.

Optional: the two blobs are already present under package/r8500-firmware/files/,
so you do NOT need to run this before building. It exists to verify provenance
or to recover the blobs if that directory is lost.

Pure Python, works on Windows / Linux / macOS. No unsquashfs, no WSL, no root.

Why this is not a simple `dd`: the .chk contains a TRX wrapping a UBI image.
UBI stores the squashfs in LEBs, and every 128 KiB PEB starts with an EC header
and a VID header (4 KiB total on this 2 KiB-page NAND). A raw slice from the
squashfs superblock therefore interleaves 4 KiB of UBI headers every 0x20000
bytes, which makes every inode/directory table pointer wrong and causes
unsquashfs / PySquashfsImage to fail. We must reassemble the LEB payloads first.

Verified layout of the 19.4 MB minimal image:
  UBI PEBs start at 0x46003a, stride 0x20000
  squashfs superblock at 0x4a103a (== PEB@0x4a003a + 0x1000)
  117 LEBs, bytes_used = 14,745,782, xz compression, 2892 inodes

Usage:
    python3 -m pip install -r requirements.txt   # PySquashfsImage==0.9.0
    python3 extract_blobs.py
"""

from __future__ import annotations

import hashlib
import struct
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent
IMG = ROOT / "firmware/openwrt-24.10.2-bcm53xx-generic-netgear_r8500-squashfs.chk"
DST = ROOT / "package/r8500-firmware/files/lib/firmware/brcm"
SB_FMT = "<IIIIIHHHHHHQQQQQQQQ"
SB_FIELDS = (
    "magic inodes mkfs_time block_size fragments compression block_log flags "
    "no_ids s_major s_minor root_inode bytes_used id_table_start "
    "xattr_id_table_start inode_table_start directory_table_start "
    "fragment_table_start lookup_table_start"
).split()


def reassemble(data: bytes) -> bytes:
    """Rebuild the continuous squashfs image out of UBI LEB payloads."""
    magic_pos = []
    pos = 0
    while True:
        p = data.find(b"hsqs", pos)
        if p < 0:
            break
        magic_pos.append(p)
        pos = p + 4
    if len(magic_pos) != 1:
        raise SystemExit(f"expected exactly one squashfs superblock, found {len(magic_pos)}")
    sq_off = magic_pos[0]

    sb = dict(zip(SB_FIELDS, struct.unpack_from(SB_FMT, data, sq_off)))
    if sb["s_major"] != 4 or sb["bytes_used"] > len(data):
        raise SystemExit("invalid squashfs superblock")
    used = sb["bytes_used"]

    # Derive UBI geometry from the EC/VID headers instead of hard-coding it.
    ubi_pos = []
    pos = 0
    while True:
        p = data.find(b"UBI#", pos)
        if p < 0:
            break
        ubi_pos.append(p)
        pos = p + 4
    if len(ubi_pos) < 2:
        raise SystemExit("no UBI erase counters found")

    stride = ubi_pos[1] - ubi_pos[0]
    vid = data.find(b"UBI!", ubi_pos[0])
    if vid < 0 or vid >= ubi_pos[0] + stride:
        raise SystemExit("cannot locate UBI VID header")
    page = vid - ubi_pos[0]
    leb_payload_off = 2 * page
    leb_size = stride - leb_payload_off

    # Find the PEB whose payload contains the squashfs superblock.
    start_peb = None
    for p in ubi_pos:
        if p + leb_payload_off <= sq_off < p + stride:
            start_peb = p
            break
    if start_peb is None:
        raise SystemExit("cannot find the UBI PEB holding the squashfs superblock")
    if sq_off - (start_peb + leb_payload_off) != 0:
        raise SystemExit("squashfs does not start at a LEB boundary")

    out = bytearray()
    p = start_peb
    while len(out) < used and p + stride <= len(data):
        if not data.startswith(b"UBI#", p):
            raise SystemExit(f"UBI EC header missing at 0x{p:x}; image layout changed")
        out += data[p + leb_payload_off:p + stride]
        p += stride

    blob = bytes(out[:used])
    print(f"  UBI stride 0x{stride:x}, page 0x{page:x}, LEB payload {leb_size} bytes")
    print(f"  merged {(len(out) + leb_size - 1) // leb_size} LEBs -> {len(blob)} bytes")
    if not blob.startswith(b"hsqs"):
        raise SystemExit("reassembly failed: no squashfs magic")
    return blob


def verify_against_sums(dst: Path) -> int:
    """Compare extracted files with the full sha256 digests in SHA256SUMS."""
    sums = ROOT / "SHA256SUMS"
    if not sums.is_file():
        print("  SHA256SUMS missing - skipping verification", file=sys.stderr)
        return 0
    expected: dict[str, str] = {}
    for line in sums.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split(None, 1)
        if len(parts) == 2:
            expected[Path(parts[1].strip()).name] = parts[0].lower()

    rc = 0
    for name in (
        "brcmfmac4366b-pcie.netgear,r8500.bin",
        "brcmfmac4366c-pcie.netgear,r8500.bin",
    ):
        f = dst / name
        if not f.is_file():
            continue
        want = expected.get(name)
        have = hashlib.sha256(f.read_bytes()).hexdigest()
        if want is None:
            print(f"  {name}: not listed in SHA256SUMS - cannot verify", file=sys.stderr)
            rc = 1
        elif have != want:
            print(f"  {name}: sha256 MISMATCH", file=sys.stderr)
            print(f"    expected {want}", file=sys.stderr)
            print(f"    actual   {have}", file=sys.stderr)
            rc = 1
        else:
            print(f"  {name}: sha256 OK")
    return rc


def main() -> int:
    if not IMG.is_file():
        print(f"missing {IMG.name}\nRe-download the minimal image from "
              "https://r8500.cooluc.com/minimal/openwrt-24.10/v24.10.2", file=sys.stderr)
        return 1
    try:
        from PySquashfsImage import SquashFsImage
    except ImportError:
        print("PySquashfsImage not installed. Run:\n"
              "  python3 -m pip install -r requirements.txt", file=sys.stderr)
        return 1

    print(f"Reading {IMG.name} ({IMG.stat().st_size} bytes)")
    blob = reassemble(IMG.read_bytes())

    # Temporary file is removed automatically: no 14 MB litter in the repo.
    # close() is required on Windows, where an open handle blocks the cleanup.
    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td) / "root.squashfs"
        tmp.write_bytes(blob)
        image = SquashFsImage.from_file(str(tmp))
        try:
            nodes = {n.path: n for n in image.root.riter()}
            wanted = [
                n for path, n in nodes.items()
                if path.startswith("/lib/firmware/brcm/") and n.is_file and "4366" in path
            ]
            if not wanted:
                raise SystemExit("no 4366 blobs found in /lib/firmware/brcm/")

            DST.mkdir(parents=True, exist_ok=True)
            print("\nExtracted blobs (these ARE the board-specific names already):")
            for n in sorted(wanted, key=lambda x: x.path):
                payload = image.read_file(n.inode)
                target = DST / Path(n.path).name
                target.write_bytes(payload)
                digest = hashlib.sha256(payload).hexdigest()
                print(f"  {len(payload):>9}  {target.name}  sha256={digest}")
                if len(payload) != n.size:
                    print(f"    WARNING: size mismatch ({len(payload)} vs inode {n.size})",
                          file=sys.stderr)
        finally:
            image.close()

    expected = [
        "brcmfmac4366b-pcie.netgear,r8500.bin",
        "brcmfmac4366c-pcie.netgear,r8500.bin",
    ]
    missing = [f for f in expected if not (DST / f).is_file()]
    if missing:
        print(f"\nMISSING expected blobs: {missing}", file=sys.stderr)
        return 1
    if verify_against_sums(DST) != 0:
        return 1
    print(f"\nOK: {len(wanted)} blobs written to {DST}")
    print("Note: the archive contains ONLY .bin files - no .txt / .clm_blob / .txcap_blob.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
