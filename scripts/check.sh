#!/bin/bash
# Builds and runs every check, in four parts at once. `swift run GhostCoreChecks` does the same in one.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -Xswiftc -warnings-as-errors 2>&1 | grep -E "error:|warning:|Build complete" | sort -u
BIN="$(swift build --show-bin-path)/GhostCoreChecks"
OUT="$(mktemp -d)"; trap 'rm -rf "$OUT"' EXIT
pids=()
for i in 1 2 3 4; do "$BIN" --part "$i/4" > "$OUT/$i" 2>&1 & pids+=($!); done
failed=0
for p in "${pids[@]}"; do wait "$p" || failed=1; done
grep -hE "^✗|^  ✗" "$OUT"/* || true
grep -hE "[0-9]+ passed, [0-9]+ failed" "$OUT"/* | awk '{p+=$1; f+=$3} END {print p " passed, " f " failed"}'
exit $failed
