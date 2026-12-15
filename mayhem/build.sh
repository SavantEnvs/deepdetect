#!/usr/bin/env bash
# mayhem/build.sh — build libdeepdetect (CPU, prebuilt libtorch, torch backend) with the sanitizer
# flags, then the libFuzzer harnesses + standalone reproducers and the self-test in mayhem/.
# Runs offline: every ExternalProject download is seeded from /opt/toolchains/deps (see Dockerfile).
set -euo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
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
for h in fuzz_csvts fuzz_jsonapi fuzz_image_predict; do
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS "${CXXF[@]}" -c "$SRC/mayhem/harnesses/$h.cc" -o "$B/$h.o"
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$B/$h.o" "$B/lsan_off.o" "${LINK[@]}" -o "$SRC/$h"
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS "$B/standalone_main.o" "$B/$h.o" "$B/lsan_off.o" "${LINK[@]}" -o "$SRC/$h-standalone"
done

# Self-test (functional oracle) over the public Runtime API. It links the same libdeepdetect build:
# a second full, unsanitized build of this project would double an already long build.
$CXX $SANITIZER_FLAGS $COVERAGE_FLAGS "${CXXF[@]}" -O1 "$SRC/mayhem/selftest.cc" "$B/lsan_off.o" "${LINK[@]}" -o "$B/dd_selftest"
echo "build.sh: done"
