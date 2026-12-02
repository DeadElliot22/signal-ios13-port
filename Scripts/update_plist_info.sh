#!/bin/sh
# PORT(iOS13): the upstream stamp step keeps failing in CI (it mutates its own declared
# output plist). BuildDetails is written deterministically after the build by
# port/patch_plist.py instead, so this is a no-op on purpose.
exit 0
