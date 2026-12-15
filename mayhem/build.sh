#!/usr/bin/env bash
# mayhem/build.sh — build libdeepdetect (CPU, prebuilt libtorch, torch backend) with the sanitizer
# flags, then the libFuzzer harnesses + standalone reproducers and the self-test in mayhem/.
# Runs offline: every ExternalProject download is seeded from /opt/toolchains/deps (see Dockerfile).
set -euo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
# Cap parallelism by the memory available: each ASan+UBSan clang job on a torch-including TU peaks
# at ~2.5 GB, and the grader / gate run this build under a 12 GB cgroup, where -j$(nproc) gets
# compilers OOM-killed mid-build.
mem_jobs() {
  local lim; lim=$(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo max)
  [ "$lim" = max ] && lim=$(awk '/MemAvailable/{print $2*1024}' /proc/meminfo)
  local j=$(( lim / (3 * 1024 * 1024 * 1024) )); [ "$j" -ge 1 ] || j=1
  local n; n=$(nproc); [ "$j" -le "$n" ] || j=$n; echo "$j"
}
: "${MAYHEM_JOBS:=$(mem_jobs)}"
: "${COVERAGE_FLAGS=}"
: "${SRC:=/mayhem}"
# rapidjson's internal stack (system header, used throughout deepdetect's JSON layer) computes
# null + offset on every parse; that UBSan pointer-overflow report fires on any request and would
# hide every other finding. oatpp's DTO field macros (src/dto/*.hpp) compute field offsets through a
# member access on raw, unconstructed memory, which UBSan's vptr check reports on every DTO. Only
# those two checks are relaxed; ASan and the rest of UBSan stay on and halting.
[ -n "$SANITIZER_FLAGS" ] && SANITIZER_FLAGS="$SANITIZER_FLAGS -fno-sanitize=pointer-overflow,vptr"
# SanCov for the project code itself (the harnesses link libFuzzer; the library needs the
# coverage instrumentation without the libFuzzer main).
FUZZ_COV=""; [ "$LIB_FUZZING_ENGINE" = "-fsanitize=fuzzer" ] && FUZZ_COV="-fsanitize=fuzzer-no-link"
export SANITIZER_FLAGS DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS
export CMAKE_POLICY_VERSION_MINIMUM=3.5
cd "$SRC"

DEPS=/opt/toolchains/deps
B="$SRC/build/fuzz"            # build/* is gitignored upstream
TORCH_DIR=$(python3 -c 'import torch,os;print(os.path.dirname(torch.__file__))')

# Seed the ExternalProject download dirs (each is URL_HASH-pinned, so CMake skips the download
# when the file is present with the right hash) and the caffe.proto file(DOWNLOAD).
seed() { mkdir -p "$B/$1/src"; cp -n "$2" "$B/$1/src/" ; }
seed protobuf     "$DEPS/protobuf-3.20.3/src/protobuf-cpp-3.20.3.tar.gz"
seed spdlog       "$DEPS/spdlog-1.15.3/src/v1.15.3.tar.gz"
seed oatpp        "$DEPS/oatpp-1.3.1/src/1.3.1.tar.gz"
seed oatpp-zlib   "$DEPS/oatpp-zlib-1.3.0-latest/src/1.3.0-latest.tar.gz"
seed oatpp-swagger "$DEPS/oatpp-swagger-1.3.1/src/1.3.1.tar.gz"
cp -n "$DEPS/caffe-proto-e82a1d51/src/caffe.proto" "$B/caffe.proto"

# Upstream hard-sets CMAKE_CXX_FLAGS, so the sanitizer/debug flags go in through a build type's
# per-config flags (appended after CMAKE_CXX_FLAGS). Clang does not know some of upstream's gcc
# -Wno-* flags, hence WARNING=OFF (drops -Werror). OpenMP off: libtorch brings its own.
# The prebuilt-torch path selects C++20, where clang + libstdc++ reject upstream's recursive
# std::vector<APIData> (incomplete type in constexpr vector members; gcc accepts it). The sources and
# the libtorch headers compile as C++17 with clang, so the compile rule appends -std=c++17 last
# (CMAKE_CXX_COMPILE_OBJECT is only defaulted by CMake when unset). FMT_USE_CONSTEXPR=0: clang rejects
# fmt's constexpr formatter for upstream's FMT_FORMAT_AS(OatppInt32) (non-literal type) before C++23.
cmake -S "$SRC" -B "$B" \
  -DCMAKE_BUILD_TYPE=Mayhem \
  -DCMAKE_CXX_FLAGS_MAYHEM="$SANITIZER_FLAGS $FUZZ_COV $DEBUG_FLAGS -O1" \
  -DCMAKE_C_FLAGS_MAYHEM="$SANITIZER_FLAGS $FUZZ_COV $DEBUG_FLAGS -O1" \
  -DCMAKE_PREFIX_PATH="$TORCH_DIR/share/cmake" \
  -DUSE_PREBUILT_TORCH=ON -DUSE_PYTORCH_WORKER=OFF -DUSE_CPU_ONLY=ON -DUSE_TORCH_CPU_ONLY=ON \
  -DUSE_SIMSEARCH=OFF -DUSE_TSNE=OFF -DUSE_NCNN=OFF -DBUILD_TESTS=OFF -DUSE_OPENMP=OFF -DWARNING=OFF \
  -DTORCHVISION_SOURCE_DIR="$DEPS/torchvision-0.27.1/src" \
  -DFETCHCONTENT_FULLY_DISCONNECTED=ON \
  -DCMAKE_CXX_COMPILE_OBJECT="<CMAKE_CXX_COMPILER> <DEFINES> <INCLUDES> <FLAGS> -std=c++17 -DFMT_USE_CONSTEXPR=0 -o <OBJECT> -c <SOURCE>"
# Upstream's ddetect target does not depend on the oatpp ExternalProjects whose headers it includes,
# so a cold parallel build can race them; build those first.
cmake --build "$B" --target oatpp oatpp-zlib oatpp-swagger -j"$MAYHEM_JOBS"
cmake --build "$B" --target ddetect -j"$MAYHEM_JOBS"

LIBDIR="$B/src"
RPATH="$LIBDIR:$TORCH_DIR/lib:$B/protobuf/src/protobuf-build:$B/pytorch_vision/src/pytorch_vision-install/lib"
LINK=(-L"$LIBDIR" -ldeepdetect -Wl,-rpath,"$RPATH")
CXXF=(-std=c++17 -I"$SRC/include")

$CXX $SANITIZER_FLAGS $DEBUG_FLAGS -c "$SRC/mayhem/lsan_off.cc" -o "$B/lsan_off.o"
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$B/standalone_main.o"
for h in fuzz_csvts fuzz_jsonapi fuzz_image_predict fuzz_image_list fuzz_model_repo; do
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS "${CXXF[@]}" -c "$SRC/mayhem/harnesses/$h.cc" -o "$B/$h.o"
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$B/$h.o" "$B/lsan_off.o" "${LINK[@]}" -o "$SRC/$h"
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS "$B/standalone_main.o" "$B/$h.o" "$B/lsan_off.o" "${LINK[@]}" -o "$SRC/$h-standalone"
done

# Self-test (extra known-answer checks) over the public Runtime API. It links the same libdeepdetect build:
# a second full, unsanitized build of this project would double an already long build.
$CXX $SANITIZER_FLAGS $COVERAGE_FLAGS "${CXXF[@]}" -O1 "$SRC/mayhem/selftest.cc" "$B/lsan_off.o" "${LINK[@]}" -o "$B/dd_selftest"
# Upstream's gtest unit tests that need no downloaded dataset (tests/CMakeLists.txt registers them
# with BUILD_TESTS=ON, whose configure step downloads datasets over the network, so they are compiled
# here directly with the same defines, include dirs and libraries CMake gave libdeepdetect). They link
# the libdeepdetect built above; mayhem/test.sh runs them with upstream's --gtest_filter=-*multigpu*
# (ut_torchapi and ut_video with the offline subset named in test.sh). ut_chain is not built: every
# test in it needs the downloaded fasterrcnn/resnet50 model repos or TensorRT.
UT_DIR="$B/ut"; mkdir -p "$UT_DIR"
DDDIR="$B/src/CMakeFiles/ddetect.dir"
UT_DEFS=$(sed -n 's/^CXX_DEFINES = //p' "$DDDIR/flags.make" | sed 's/ -Dddetect_EXPORTS//')
UT_INCS=$(sed -n 's/^CXX_INCLUDES = //p' "$DDDIR/flags.make")
# The libraries libdeepdetect links (relative to $B/src), as tests/CMakeLists.txt's COMMON_LINK_LIBS.
UT_LIBS=$(sed 's/.*libdeepdetect\.so\.[0-9.]* //; s/CMakeFiles[^ ]*\.o //g' "$DDDIR/link.txt")
UT_CXXF="-std=c++17 -DFMT_USE_CONSTEXPR=0 -DUSE_COMMAND_LINE -DUSE_HTTP_SERVER_OATPP -DUSE_JSON_API -DBOOST_STACKTRACE_USE_BACKTRACE -DBOOST_STACKTRACE_LINK"
# ut_oatpp also links oatpp's own test library, as tests/CMakeLists.txt does (liboatpp-test.a).
build_ut() {
  local t="$1" extra=""
  [ "$t" = oatpp ] && extra="$B/oatpp/src/oatpp/src/liboatpp-test.a"
  ( cd "$B/src" && eval "$CXX $SANITIZER_FLAGS $COVERAGE_FLAGS -g -O1 $UT_CXXF $UT_DEFS -DDEEPDETECT_SOURCE_DIR=\\\"$SRC\\\" $UT_INCS \
      \"$SRC/tests/ut-$t.cc\" \"$B/lsan_off.o\" $extra -L. -ldeepdetect $UT_LIBS -lgtest -lgtest_main -lpthread \
      -Wl,-rpath,\"$RPATH\" -o \"$UT_DIR/ut_${t//-/_}\"" )
}
# ut_graph's time-series tests read the sinus dataset that tests/CMakeLists.txt generates at
# configure time with examples/all/sinus/gen.py (seeded numpy, offline) into build/examples/all/sinus.
SINUS="$SRC/build/examples/all/sinus"
if [ ! -d "$SINUS/train" ]; then
  mkdir -p "$SINUS"; cp "$SRC/examples/all/sinus/gen.py" "$SINUS/"
  ( cd "$SINUS" && python3 -I ./gen.py )
fi
pids=()
for t in common detection-map-v2 imgdataaug apidata dto embedded-runtime retired-backends graph oatpp torchapi video; do
  build_ut "$t" & pids+=($!)
  if [ "${#pids[@]}" -ge "$MAYHEM_JOBS" ]; then wait "${pids[0]}"; pids=("${pids[@]:1}"); fi
done
for p in "${pids[@]}"; do wait "$p"; done

echo "build.sh: done"
