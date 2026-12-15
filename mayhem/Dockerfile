# syntax=docker/dockerfile:1.7
# Commit image for deepdetect (savantenvs). Builds libdeepdetect (CPU, prebuilt libtorch) with
# ASan+UBSan and the libFuzzer harnesses in mayhem/.
FROM ghcr.io/savantenvs/base:20261023

ARG COMMIT
ARG REPO_URL
ARG SOURCE_DATE_EPOCH
ARG SANITIZER_FLAGS
ARG COVERAGE_FLAGS=
ARG MAYHEM_JOBS=

USER root
RUN [ -n "$SOURCE_DATE_EPOCH" ] && repro-sources-list.sh || true ; \
    apt-get update && apt-get install -yq --no-install-recommends \
      ca-certificates git cmake make pkg-config curl python3-pip python3-dev python3-numpy python3-yaml \
      zlib1g-dev libgoogle-glog-dev libgflags-dev libeigen3-dev libopencv-dev \
      libboost-dev libboost-filesystem-dev libboost-thread-dev libboost-system-dev libboost-iostreams-dev \
      libboost-program-options-dev libboost-regex-dev libboost-date-time-dev libboost-chrono-dev \
      libboost-stacktrace-dev libssl-dev libcurlpp-dev libcurl4-openssl-dev libopenblas-dev libhdf5-dev \
      libleveldb-dev libsnappy-dev liblmdb-dev libutfcpp-dev rapidjson-dev libmapbox-variant-dev \
      libarchive-dev libgoogle-perftools-dev libgtest-dev \
 && rm -rf /var/lib/apt/lists/*

# Prebuilt CPU libtorch 2.12.1 (CMakeLists requires Torch 2.12.1 EXACT). Installed system-wide like an
# apt library (it only ships as shared objects), not under /opt/toolchains.
RUN python3 -m pip install --no-cache-dir --break-system-packages typing_extensions \
 && python3 -m pip install --no-cache-dir --break-system-packages torch==2.12.1 \
      --index-url https://download.pytorch.org/whl/cpu \
 && python3 -c 'import torch; assert torch.__version__.startswith("2.12.1")'

# Everything upstream's CMake downloads at build time (ExternalProject URL tarballs, all URL_HASH-pinned,
# the caffe.proto file(DOWNLOAD), and the torchvision git checkout) is fetched once, pinned, into
# /opt/toolchains/deps; build.sh seeds the build tree from here so the build runs offline.
RUN set -e; D=/opt/toolchains/deps; \
    fetch() { mkdir -p "$1"; curl -fsSL -o "$1/$2" "$3"; echo "$4  $1/$2" | sha256sum -c -; }; \
    fetch $D/protobuf-3.20.3/src protobuf-cpp-3.20.3.tar.gz https://github.com/protocolbuffers/protobuf/releases/download/v3.20.3/protobuf-cpp-3.20.3.tar.gz e51cc8fc496f893e2a48beb417730ab6cbcb251142ad8b2cd1951faa5c76fe3d; \
    fetch $D/spdlog-1.15.3/src v1.15.3.tar.gz https://github.com/gabime/spdlog/archive/refs/tags/v1.15.3.tar.gz 15a04e69c222eb6c01094b5c7ff8a249b36bb22788d72519646fb85feb267e67; \
    fetch $D/oatpp-1.3.1/src 1.3.1.tar.gz https://github.com/oatpp/oatpp/archive/1.3.1.tar.gz 9dd31f005ab0b3e8895a478d750d7dbce99e42750a147a3c42a9daecbddedd64; \
    fetch $D/oatpp-zlib-1.3.0-latest/src 1.3.0-latest.tar.gz https://github.com/oatpp/oatpp-zlib/archive/1.3.0-latest.tar.gz 54a3b40248e3be0a5a93b3015b614861adbc8894efb25458c7930a74eccf4a9e; \
    fetch $D/oatpp-swagger-1.3.1/src 1.3.1.tar.gz https://github.com/oatpp/oatpp-swagger/archive/1.3.1.tar.gz c2ec7d07f4dedbd4a2fef5ee450a839000b59be73fadbe1fbe67857752482a9f; \
    fetch $D/caffe-proto-e82a1d51/src caffe.proto https://raw.githubusercontent.com/jolibrain/caffe/master/src/caffe/proto/caffe.proto e82a1d51635be93e964c6debcb4cd76514fada46348fa7b30355c14850767360; \
    git clone -q --depth 1 -b v0.27.1 https://github.com/pytorch/vision.git $D/torchvision-0.27.1/src; \
    test "$(git -C $D/torchvision-0.27.1/src rev-parse HEAD)" = "$(git -C $D/torchvision-0.27.1/src rev-list -n1 v0.27.1)"; \
    rm -rf $D/torchvision-0.27.1/src/.git; chmod -R a+rX,a-w $D

USER mayhem
WORKDIR /mayhem
COPY --chown=2000:2000 . /mayhem

RUN if [ -x /opt/mayhem/ccache/prefill ]; then /opt/mayhem/ccache/prefill bash mayhem/build.sh; \
    else bash mayhem/build.sh; fi

RUN if [ -f mayhem/test.sh ]; then bash mayhem/test.sh; else echo "no mayhem/test.sh"; fi

LABEL org.opencontainers.image.source="${REPO_URL}" \
      org.opencontainers.image.revision="${COMMIT}" \
      rlenv.tier="commit" \
      rlenv.source_date_epoch="${SOURCE_DATE_EPOCH}" \
      rlenv.user="mayhem"

USER mayhem
WORKDIR /mayhem
