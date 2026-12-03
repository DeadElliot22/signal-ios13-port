#!/usr/bin/env python3
"""PORT: make an executable load the embedded libswift_Concurrency.dylib strongly.

Swift back-deploys Concurrency to iOS 13 by embedding libswift_Concurrency.dylib and
*weak*-linking it (LC_LOAD_WEAK_DYLIB). On the Odyssey jailbreak (iOS 13.2.3),
jailbreakd only adds the cdhashes of an executable's ordinary LC_LOAD_DYLIB
dependencies to the trust cache at spawn. The weak one is never trusted, so the kernel
rejects it ("is adhoc signed ... unsuitable CT policy 0 ... code signature validation
failed"). Because the import is weak, dyld carries on without it. The first
use of `Task` then gets NULL metadata from swift_getTypeByMangledName and the app
segfaults in MessageSender.init during AppSetup.start.

Rewriting the load command to LC_LOAD_DYLIB (same layout, only the cmd id changes) makes
jailbreakd trust the dylib like every other embedded framework. Run it before code signing.

usage: strong_link_concurrency.py [--check] <mach-o> [<mach-o> ...]
  --check  change nothing; exit 1 if any file still weak-links libswift_Concurrency.
"""
import struct
import sys

MH_MAGIC_64 = 0xFEEDFACF
LC_LOAD_DYLIB = 0xC
LC_LOAD_WEAK_DYLIB = 0x80000018
TARGET = "/libswift_Concurrency.dylib"


def weak_concurrency_cmds(d):
    """Yield (offset, install_name) for each weak load of libswift_Concurrency."""
    if struct.unpack_from("<I", d, 0)[0] != MH_MAGIC_64:
        raise SystemExit("not a thin 64-bit Mach-O (port builds are arm64 only)")
    ncmds = struct.unpack_from("<I", d, 16)[0]
    off = 32
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", d, off)
        if cmd == LC_LOAD_WEAK_DYLIB:
            name_off = struct.unpack_from("<I", d, off + 8)[0]
            name = bytes(d[off + name_off:d.index(0, off + name_off)]).decode()
            if name.endswith(TARGET):
                yield off, name
        off += size


def main(argv):
    check = "--check" in argv
    paths = [a for a in argv if a != "--check"]
    if not paths:
        raise SystemExit(__doc__)
    bad = 0
    for p in paths:
        d = bytearray(open(p, "rb").read())
        hits = list(weak_concurrency_cmds(d))
        if check:
            bad += len(hits)
            print("%s: %s" % (p, "WEAK libswift_Concurrency" if hits else "ok"))
            continue
        for off, name in hits:
            struct.pack_into("<I", d, off, LC_LOAD_DYLIB)
        if hits:
            open(p, "wb").write(d)
        print("%s: %d weak load(s) of libswift_Concurrency made strong" % (p, len(hits)))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
