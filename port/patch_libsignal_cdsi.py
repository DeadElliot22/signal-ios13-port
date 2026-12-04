#!/usr/bin/env python3
"""Point the prebuilt libsignal 0.42 (LibSignalClient) at the current CDSI enclave.

The 0f6fd79c... CDSI enclave that 0.42 knows was retired (cdsi.signal.org/v1/<id> answers 404).
Two places in the binary carry its 32-byte ID:

  * cds2::new_handshake looks up ACCEPTABLE_SW_ADVISORIES by enclave ID, and the compiler
    inlined that compare as four movz/movk-built quadwords. Unless the current enclave matches
    here, attestation fails with "TCB contains unmitigated unaccepted advisory ids:
    [INTEL-SA-00615]". The entry grants exactly the advisories current libsignal grants the
    current enclave (rust/attest/src/constants.rs: INTEL-SA-00615, INTEL-SA-00657).
  * raw copies: the advisory table key and libsignal-net's production CDSI endpoint config,
    which Net.cdsiLookup connects with.

Each is rewritten to the current production enclave, ENCLAVE_ID_CDSI_PROD. Byte-for-byte same
length, code untouched apart from the immediates. The framework must be re-signed afterwards.

usage: patch_libsignal_cdsi.py <LibSignalClient binary> [--check]
"""
import struct, sys

OLD = bytes.fromhex("0f6fd79cdfdaa5b2e6337f534d3baf999318b0c462a7ac1f41297a3e4b424a57")
NEW = bytes.fromhex("15637fa1e54fe655176d3df1a9f94b87c01ed377acaa570682dc5d72c95ef07b")


def find_movseq(d, q):
    """Offsets of `movz xN, #q[0:16]; movk xN, #q[16:32], lsl 16; ... lsl 48` (4-aligned)."""
    want = [(q >> (16 * hw)) & 0xffff for hw in range(4)]
    hits = []
    for off in range(0, len(d) - 16, 4):
        i0 = struct.unpack_from("<I", d, off)[0]
        if i0 & 0xffe00000 != 0xd2800000 or (i0 >> 5) & 0xffff != want[0]:
            continue
        rd = i0 & 31
        if all(
            (lambda ins: ins & 0xffe0001f == (0xf2800000 | (hw << 21) | rd) and (ins >> 5) & 0xffff == want[hw])(
                struct.unpack_from("<I", d, off + 4 * hw)[0])
            for hw in (1, 2, 3)
        ):
            hits.append(off)
    return hits


def main():
    path = sys.argv[1]
    check = "--check" in sys.argv[2:]
    d = bytearray(open(path, "rb").read())
    if d[:4] != b"\xcf\xfa\xed\xfe":
        sys.exit("%s: not a thin 64-bit Mach-O" % path)

    old_quads = [struct.unpack_from("<Q", OLD, 8 * k)[0] for k in range(4)]
    new_quads = [struct.unpack_from("<Q", NEW, 8 * k)[0] for k in range(4)]
    old_seq = [find_movseq(d, q) for q in old_quads]
    new_seq = [find_movseq(d, q) for q in new_quads]

    if check:
        ok = d.count(OLD) == 0 and all(len(h) == 0 for h in old_seq) and all(len(h) == 1 for h in new_seq)
        print("libsignal CDSI enclave:", "current" if ok else "NOT patched")
        sys.exit(0 if ok else 1)

    if all(len(h) == 1 for h in new_seq) and d.count(OLD) == 0:
        print("already patched")
        return
    for k, hits in enumerate(old_seq):
        if len(hits) != 1:
            sys.exit("quadword %d of the old enclave: expected 1 inlined compare, found %d "
                     "(libsignal version changed?)" % (k, len(hits)))
        off = hits[0]
        for hw in range(4):
            ins = struct.unpack_from("<I", d, off + 4 * hw)[0]
            ins = (ins & ~(0xffff << 5)) | (((new_quads[k] >> (16 * hw)) & 0xffff) << 5)
            struct.pack_into("<I", d, off + 4 * hw, ins)
    raw = d.count(OLD)
    if raw == 0:
        sys.exit("no raw copy of the old enclave ID (libsignal version changed?)")
    d[:] = d.replace(OLD, NEW)
    open(path, "wb").write(d)
    print("patched 4 inlined quadwords and %d raw copies" % raw)


if __name__ == "__main__":
    main()
