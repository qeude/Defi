#!/usr/bin/env bash
# Compares the Blood engine with the Swift one on random cases. Usage: blood/parity.sh [CASES]
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
cases=${1:-40000}
jobs=8
mkdir -p build
../script/blood.sh build defi --emit staticlib --emit-header build/defi.h -o build/libdefi.a
# The archive is no build input of the package, so a changed one needs a new link.
rm -f parity/.build/release/parity
../script/build_slot.sh swift build -c release -Xswiftc -enable-testing --package-path parity
pids=()
for ((i = 0; i < jobs; i++)); do
  parity/.build/release/parity $((i * cases / jobs)) $((cases / jobs)) &
  pids+=($!)
done
status=0
for pid in "${pids[@]}"; do wait "$pid" || status=1; done
exit "$status"
