#!/usr/bin/env bash
# mayhem/test.sh — run deepdetect's own gtest unit tests (the ones upstream's CI runs via
# `ctest -E multigpu` that need no downloaded dataset; ut_graph's sinus data is generated offline),
# plus mayhem/selftest.cc's known-answer checks,
# all built by mayhem/build.sh, and report CTRF counts from the gtest JSON reports.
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

UT_DIR="$SRC/build/fuzz/ut"
# Upstream test binary -> number of TESTs in it (a binary that crashes, exits early or writes no
# report counts all of its tests as failed).
declare -A UT_EXPECTED=(
  [ut_common]=1 [ut_detection_map_v2]=5 [ut_imgdataaug]=7 [ut_apidata]=4
  [ut_dto]=2 [ut_embedded_runtime]=3 [ut_retired_backends]=2
  [ut_graph]=7 [ut_oatpp]=1 [ut_torchapi]=11 [ut_video]=1
)
# Per-binary gtest filter: upstream's ctest filter, plus the tests that need a GPU, which this CPU-only
# build lacks: ut_graph's simple_cuda (compiled unconditionally; its *_gpu tests only exist without
# CPU_ONLY, which this build defines) and ut_oatpp's test_services, whose create request sets
# "gpu":true and gets 400 "GPU is not available" from the CPU-only torch backend.
declare -A UT_FILTER=(
  [ut_graph]='-*multigpu*:*_gpu:*simple_cuda'
  [ut_oatpp]='-*multigpu*:oatpp_jsonapi.test_services'
  # ut_torchapi: only the tests that need no downloaded model or dataset (the rest read about 16
  # deepdetect.com tarballs under ../examples/torch/ that upstream's CMake fetches): the csvts
  # N-BEATS / temporal-transformer training tests, which read only the generated sinus dataset and
  # create their own repo in cwd, and four tests on in-memory data. The tests inside #if !CPU_ONLY
  # blocks are not compiled in this build.
  [ut_torchapi]='inputconn.txt_tokenize_ordered_words:torchapi.compute_bbox_stats:torchapi.map_false_negative:torchapi.service_train_csvts_nbeats:torchapi.service_train_csvts_nbeats_db:torchapi.service_train_csvts_nbeats_multiple_testsets:torchapi.service_train_csvts_nbeats_resume_fail:torchapi.service_train_csvts_nbeats_forecast:torchapi.service_train_ttransformer_forecast:torchapi.nbeats_extract_layers_simple:torchapi.nbeats_extract_layer_complete'
  # ut_video: video.resource needs the downloaded examples/all/video and fasterrcnn repo;
  # open_nonexisting_video needs nothing (it asserts the 400 for a missing file).
  [ut_video]='-*multigpu*:video.resource'
  # ut_chain is not run: every test in it needs the downloaded fasterrcnn/resnet50 repos or TensorRT.
)
SELFTEST_EXPECTED=8
passed=0 failed=0 skipped=0
WORK=$(mktemp -d "${TMPDIR:-/tmp}/ddtest.XXXXXX")

# ut_graph opens ../../examples/graph/recurrent.prototxt (the source tree) and ../examples/all/sinus
# (the build tree), relative to ctest's cwd build/tests; recreate that layout in scratch so the
# repositories the tests create stay out of the source tree. ut_oatpp creates ./examples/<repo>.
# ut_torchapi and ut_video use the same layout (../examples/all/sinus; their repos go in cwd).
mkdir -p "$WORK/o/examples"
for d in g t v; do
  mkdir -p "$WORK/$d/build/tests"
  ln -s "$SRC/examples" "$WORK/$d/examples"
  ln -s "$SRC/build/examples" "$WORK/$d/build/examples"
done
declare -A UT_CWD=( [ut_graph]="$WORK/g/build/tests" [ut_oatpp]="$WORK/o"
  [ut_torchapi]="$WORK/t/build/tests" [ut_video]="$WORK/v/build/tests" )

for ut in ut_common ut_detection_map_v2 ut_imgdataaug ut_apidata ut_dto ut_embedded_runtime ut_retired_backends ut_graph ut_oatpp ut_torchapi ut_video; do
  exp=${UT_EXPECTED[$ut]}
  bin="$UT_DIR/$ut"
  if [ ! -x "$bin" ]; then
    echo "test.sh: $bin missing — run mayhem/build.sh first" >&2
    failed=$(( failed + exp )); continue
  fi
  json="$WORK/$ut.json"
  ( cd "${UT_CWD[$ut]:-$WORK}" && OMP_NUM_THREADS=1 "$bin" --gtest_filter="${UT_FILTER[$ut]:--*multigpu*}" \
      --gtest_output=json:"$json" ) \
    > "$WORK/$ut.log" 2>&1
  rc=$?
  read -r p f s < <(python3 -I - "$json" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    print(0, 0, 0); sys.exit()
p = f = s = 0
for suite in d.get("testsuites", []):
    for t in suite.get("testsuite", []):
        if t.get("status") != "RUN" or t.get("result") == "SKIPPED":
            s += 1
        elif t.get("failures"):
            f += 1
        else:
            p += 1
print(p, f, s)
PY
)
  missing=$(( exp - p - f - s )); [ "$missing" -gt 0 ] && f=$(( f + missing ))
  [ "$rc" -ne 0 ] && [ "$f" -eq 0 ] && f=1
  echo "$ut: passed=$p failed=$f skipped=$s (rc=$rc)"
  [ "$f" -gt 0 ] && tail -40 "$WORK/$ut.log"
  passed=$(( passed + p )); failed=$(( failed + f )); skipped=$(( skipped + s ))
done

BIN="$SRC/build/fuzz/dd_selftest"
if [ ! -x "$BIN" ]; then
  echo "test.sh: $BIN missing — run mayhem/build.sh first" >&2
  failed=$(( failed + SELFTEST_EXPECTED ))
else
  out=$(OMP_NUM_THREADS=1 "$BIN" 2>/dev/null); rc=$?
  printf '%s\n' "$out" | grep -E '^(PASS|FAIL)|^  got:' || true
  p=$(printf '%s\n' "$out" | grep -c '^PASS ' || true)
  f=$(printf '%s\n' "$out" | grep -c '^FAIL ' || true)
  missing=$(( SELFTEST_EXPECTED - p - f )); [ "$missing" -gt 0 ] && f=$(( f + missing ))
  [ "$rc" -ne 0 ] && [ "$f" -eq 0 ] && f=1
  echo "dd_selftest: passed=$p failed=$f (rc=$rc)"
  passed=$(( passed + p )); failed=$(( failed + f ))
fi
rm -rf "$WORK"
emit_ctrf gtest "$passed" "$failed" "$skipped"
