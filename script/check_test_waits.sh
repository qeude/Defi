#!/usr/bin/env bash
# Fails when a Swift test waits on real time without saying why. Sleeps and deadline loops make
# `verify` slow and flaky: drive time with a virtual clock and await the event instead (AGENTS.md,
# Tests). A wait the test cannot avoid, such as a real AppKit or CoreGraphics callback, carries
# `// real-time: <why>` on its line or one of the three above. Desktop E2E tests and fixtures may wait.
# Usage: script/check_test_waits.sh [DIR...]   (default: Tests)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

[[ $# -gt 0 ]] || set -- Tests
[[ -d $1 ]] || exit 0
find "$@" -name '*.swift' ! -path '*/Fixtures/*' ! -name 'Desktop*E2ETests.swift' -print0 | sort -z |
  xargs -0 awk '
    FNR == 1 { marked = -9 }
    /\/\/ real-time: [^ ]/ { marked = FNR }
    /Thread\.sleep|usleep\(|Task\.sleep|\.run\(until:|Date\(\) < |ContinuousClock\.now < / &&
      FNR - marked > 3 {
      printf "%s:%d: real-time wait without a `// real-time: <why>` reason: %s\n", FILENAME, FNR, $0
      found = 1
    }
    END { exit found }
  '
