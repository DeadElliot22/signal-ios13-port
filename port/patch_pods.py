#!/usr/bin/env python3
"""Patch pinned third-party pods that no longer compile under Xcode 16's Swift.

Applied after `pod install`; idempotent. Each patch is a PORT marker comment.

MobileCoin v6.0.0, FogView+TxOutFetcher.swift: the result of `flatMap` over the
query completion is inferred as `Result<UInt64?, ConnectionError>` by newer
compilers where the older one flattened it, so the optional binding yields a
Result where a UInt64 is expected. Cast through both shapes.
"""
import os, sys

PATCHES = [
    (
        "MobileCoin/Sources/Common/Fog/View/FogView+TxOutFetcher.swift",
        """                case .success(let nextRoundTargetBlockCount):
                    if let nextRoundTargetBlockCount = nextRoundTargetBlockCount {""",
        """                case .success(let rawTargetBlockCount):
                    // PORT: newer Swift infers the flatMap result as Result<UInt64?, ConnectionError>
                    // instead of UInt64?, so resolve whichever shape we actually got.
                    let nextRoundTargetBlockCountRaw: UInt64? = {
                        if let direct = rawTargetBlockCount as? UInt64 { return direct }
                        if let nested = rawTargetBlockCount as? Result<UInt64?, ConnectionError> {
                            return (try? nested.get()) ?? nil
                        }
                        return nil
                    }()
                    if let nextRoundTargetBlockCount = nextRoundTargetBlockCountRaw {""",
    ),
]


def main(root="Pods"):
    rc = 0
    for rel, old, new in PATCHES:
        path = os.path.join(root, rel)
        if not os.path.exists(path):
            print("MISSING", path)
            rc = 1
            continue
        src = open(path, encoding="utf-8").read()
        if "PORT: newer Swift infers" in src:
            print("already patched", rel)
            continue
        if old not in src:
            print("PATTERN NOT FOUND in", rel)
            rc = 1
            continue
        os.chmod(path, 0o644)  # CocoaPods downloads are read-only
        open(path, "w", encoding="utf-8", newline="").write(src.replace(old, new, 1))
        print("patched", rel)
    return rc


if __name__ == "__main__":
    sys.exit(main(*(sys.argv[1:2] or ["Pods"])))