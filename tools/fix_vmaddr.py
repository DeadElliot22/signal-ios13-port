"""Rewrite segment vmaddrs of dyld-shared-cache dylibs so they form a normal,
contiguous, page-aligned layout. Only vmaddr values change; file offsets, the
symbol table and dyld_info stay where they are, so they remain valid.

usage: py -3.12 fix_vmaddr.py <dylib> [...]
"""
import struct, sys

LC_SEGMENT_64 = 0x19
BASE = 0x100000000


def fix(path):
    d = bytearray(open(path, "rb").read())
    ncmds = struct.unpack_from("<I", d, 16)[0]
    off = 32
    segs = []
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", d, off)
        if cmd == LC_SEGMENT_64:
            name = bytes(d[off + 8:off + 24]).rstrip(b"\0").decode()
            fileoff = struct.unpack_from("<Q", d, off + 40)[0]
            segs.append((name, off, fileoff, 0))
        off += size
    if not segs or segs[0][0] != "__TEXT":
        print("skip (first segment is %s): %s" % (segs[0][0] if segs else "-", path))
        return False
    changed = 0
    for name, off, fileoff, filesize in segs:
        new = BASE + fileoff if name != "__LINKEDIT" else BASE + fileoff
        old = struct.unpack_from("<Q", d, off + 24)[0]
        if old != new:
            struct.pack_into("<Q", d, off + 24, new)
            changed += 1
    open(path, "wb").write(d)
    print("%-34s vmaddrs fixed: %d" % (path.rsplit("\\", 1)[-1], changed))
    return True


for p in sys.argv[1:]:
    fix(p)