#!/usr/bin/env bash
# mayhem/test.sh — run deepdetect's functional self-test (built by mayhem/build.sh) over the public
# in-process API and report CTRF counts. Known-answer checks: status codes, the CSV connector's
# computed scaling bounds, the prediction payload, and error codes for bad requests.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${SRC:=/mayhem}"
cd "$SRC"

emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

EXPECTED=8
BIN="$SRC/build/fuzz/dd_selftest"
if [ ! -x "$BIN" ]; then
  echo "test.sh: $BIN missing — run mayhem/build.sh first" >&2
  emit_ctrf dd-selftest 0 "$EXPECTED"; exit 1
fi
out=$(OMP_NUM_THREADS=1 "$BIN" 2>/dev/null); rc=$?
printf '%s\n' "$out" | grep -E '^(PASS|FAIL)|^  got:' || true
passed=$(printf '%s\n' "$out" | grep -c '^PASS ' || true)
failed=$(printf '%s\n' "$out" | grep -c '^FAIL ' || true)
# A check that never reported (crash, early exit) counts as failed.
missing=$(( EXPECTED - passed - failed )); [ "$missing" -gt 0 ] && failed=$(( failed + missing ))
[ "$rc" -ne 0 ] && [ "$failed" -eq 0 ] && failed=1
emit_ctrf dd-selftest "$passed" "$failed"
