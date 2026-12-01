#!/usr/bin/env python3
"""Patch pinned third-party pods that no longer compile under Xcode 16's Swift.

Applied after `pod install`; idempotent. Each patch carries a PORT marker comment.

MobileCoin v6.0.0, FogView+TxOutFetcher.swift: the query completion's `flatMap`
result is inferred as `Result<UInt64?, any Error>` by newer compilers where the
older one produced `Result<UInt64?, ConnectionError>`. That breaks (a) the
optional binding feeding `targetBlockCount: UInt64?` and (b) the failure branch
feeding `completion: (Result<(), ConnectionError>)`. Normalise both.
"""
import os, sys

FILE = "MobileCoin/Sources/Common/Fog/View/FogView+TxOutFetcher.swift"

PATCHES = [
    (
        "PORT: newer Swift infers the flatMap result",
        """                case .success(let nextRoundTargetBlockCount):
                    if let nextRoundTargetBlockCount = nextRoundTargetBlockCount {""",
        """                case .success(let rawTargetBlockCount):
                    // PORT: newer Swift infers the flatMap result as Result<UInt64?, Error>
                    // rather than Result<UInt64?, ConnectionError>, so the binding can hand
                    // back either shape. Reduce to the UInt64? the call actually wants.
                    let nextRoundTargetBlockCountRaw: UInt64? = {
                        if let direct = rawTargetBlockCount as? UInt64 { return direct }
                        if let nested = rawTargetBlockCount as? Result<UInt64?, ConnectionError> {
                            return (try? nested.get()) ?? nil
                        }
                        return nil
                    }()
                    if let nextRoundTargetBlockCount = nextRoundTargetBlockCountRaw {""",
    ),
    (
        "PORT: failure may be erased to Error",
        """                case .failure(let error):
                    completion(.failure(error))""",
        """                case .failure(let error):
                    // PORT: the failure type is erased to `any Error` by newer inference.
                    completion(.failure(error as? ConnectionError
                        ?? .invalidServerResponse(String(describing: error))))""",
    ),
]


def main(root="Pods"):
    path = os.path.join(root, FILE)
    if not os.path.exists(path):
        print("MISSING", path)
        return 1
    src = open(path, encoding="utf-8").read()
    changed = False
    for marker, old, new in PATCHES:
        if marker in src:
            print("already patched:", marker)
            continue
        if old not in src:
            print("PATTERN NOT FOUND:", marker)
            return 1
        src = src.replace(old, new, 1)
        changed = True
    if changed:
        os.chmod(path, 0o644)  # CocoaPods downloads are read-only
        open(path, "w", encoding="utf-8", newline="").write(src)
        print("patched", FILE)
    return 0


if __name__ == "__main__":
    sys.exit(main(*(sys.argv[1:2] or ["Pods"])))
