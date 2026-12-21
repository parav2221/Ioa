#!/usr/bin/env python3
"""
inject_dylib.py - Manual Mach-O LC_LOAD_DYLIB injector
Usage: python3 inject_dylib.py <binary> <dylib_path>
"""

import sys
import struct
import os

MH_MAGIC_64    = 0xFEEDFACF
LC_LOAD_DYLIB  = 0x0000000C
MH_EXECUTE     = 0x2
MH_DYLIB       = 0x6

def read_u32(data, off): return struct.unpack_from('<I', data, off)[0]
def read_u64(data, off): return struct.unpack_from('<Q', data, off)[0]
def write_u32(data, off, v): struct.pack_into('<I', data, off, v)

def inject(binary_path, dylib_name):
    with open(binary_path, 'rb') as f:
        data = bytearray(f.read())

    magic = read_u32(data, 0)
    if magic != MH_MAGIC_64:
        print(f"[inject] Not a 64-bit Mach-O: {hex(magic)}")
        return False

    ncmds    = read_u32(data, 16)
    sizeofcmds = read_u32(data, 20)
    flags    = read_u32(data, 24)

    # Build LC_LOAD_DYLIB command
    dylib_bytes = dylib_name.encode() + b'\x00'
    # Align to 8 bytes
    pad = (8 - (len(dylib_bytes) % 8)) % 8
    dylib_bytes += b'\x00' * pad

    lc_size = 24 + len(dylib_bytes)
    lc = struct.pack('<IIIIIII',
                     LC_LOAD_DYLIB,  # cmd
                     lc_size,        # cmdsize
                     24,             # name offset (after header)
                     2,              # timestamp
                     0x10000,        # current_version (1.0)
                     0x10000,        # compatibility_version (1.0)
                     0) + dylib_bytes

    # Remove code signature if present
    LC_CODE_SIGNATURE = 0x1d
    offset = 32  # sizeof(mach_header_64)
    new_cmds = bytearray()
    removed_sig = False
    for _ in range(ncmds):
        cmd  = read_u32(data, offset)
        size = read_u32(data, offset + 4)
        if cmd == LC_CODE_SIGNATURE:
            removed_sig = True
            offset += size
            continue
        new_cmds += data[offset:offset+size]
        offset += size

    # Insert our new LC
    new_cmds += lc

    # Rebuild header
    new_ncmds = ncmds - (1 if removed_sig else 0) + 1
    new_sizeofcmds = len(new_cmds)

    write_u32(data, 16, new_ncmds)
    write_u32(data, 20, new_sizeofcmds)

    # Write new commands back (start at offset 32)
    hdr_end = 32 + sizeofcmds
    data[32:hdr_end] = new_cmds.ljust(sizeofcmds, b'\x00')

    with open(binary_path, 'wb') as f:
        f.write(data)

    print(f"[inject] Success: {dylib_name} -> {binary_path}")
    return True

if __name__ == '__main__':
    if len(sys.argv) < 3:
        print(f"Usage: {sys.argv[0]} <binary> <@rpath/lib.dylib>")
        sys.exit(1)
    ok = inject(sys.argv[1], sys.argv[2])
    sys.exit(0 if ok else 1)
