#!/usr/bin/env python3
"""Validate an Android sparse image (img2simg output) against a partition size.

Usage: verify-sparse.py <image> <expected-expanded-bytes>

Exits non-zero when the header is malformed, a chunk runs past EOF, the chunk
table is inconsistent, or the expanded size differs from the expected value.
Prints a short report so CI logs show what was actually produced.
"""

import struct
import sys

SPARSE_MAGIC = 0xED26FF3A
CHUNK_TYPES = {0xCAC1: "raw", 0xCAC2: "fill", 0xCAC3: "don't care", 0xCAC4: "crc32"}


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    path, expected = sys.argv[1], int(sys.argv[2])

    with open(path, "rb") as f:
        data = f.read()

    if len(data) < 28:
        print(f"{path}: file too short for a sparse header")
        return 1

    magic, major, minor, file_hdr_sz, chunk_hdr_sz, blk_sz, total_blks, total_chunks, _csum = (
        struct.unpack("<IHHHHIIII", data[:28])
    )
    if magic != SPARSE_MAGIC:
        print(f"{path}: not an Android sparse image (magic 0x{magic:08X})")
        return 1
    if blk_sz not in (2048, 4096, 8192, 16384, 32768, 65536):
        print(f"{path}: unexpected block size {blk_sz}")
        return 1

    expanded = total_blks * blk_sz
    offset = file_hdr_sz
    seen_blocks = 0
    for i in range(total_chunks):
        if offset + chunk_hdr_sz > len(data):
            print(f"{path}: chunk {i} header runs past EOF")
            return 1
        ctype, _reserved, chunk_sz, total_sz = struct.unpack("<HHII", data[offset : offset + 12])
        if ctype not in CHUNK_TYPES:
            print(f"{path}: chunk {i} has unknown type 0x{ctype:04X}")
            return 1
        if chunk_sz > total_blks - seen_blocks:
            print(f"{path}: chunk {i} overflows the declared block count")
            return 1
        if offset + total_sz > len(data):
            print(f"{path}: chunk {i} data runs past EOF")
            return 1
        seen_blocks += chunk_sz
        offset += total_sz

    if seen_blocks != total_blks:
        print(f"{path}: chunks cover {seen_blocks} blocks, header says {total_blks}")
        return 1

    gib = expanded / (1024**3)
    print(
        f"{path}: sparse v{major}.{minor}, blk {blk_sz}, {total_chunks} chunks, "
        f"file {len(data) / (1024**2):.1f} MiB -> expands to {expanded} bytes ({gib:.2f} GiB)"
    )

    if expanded != expected:
        print(f"{path}: expanded size {expanded} != expected {expected}")
        return 1

    print(f"{path}: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
