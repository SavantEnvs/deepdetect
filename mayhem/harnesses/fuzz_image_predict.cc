// Image input connector on a torch image-classification service (native resnet18 template, so no
// weights are needed). The input is an image file; the harness predicts on it twice through the
// public API: once by file path (DDImg::read_file / cv::imread) and once as an inline base64
// payload (base64 detection + DDImg::read_mem / cv::imdecode). Reaches src/imginputfileconn.h,
// backends/torch/torchinputconns.cc (ImgTorchInputFileConn::transform), torchlib predict and the
// supervised output connector.
//
// The service is created once per process and only used for predict, which does not change it.
#include <deepdetect/runtime.h>
#include <cstdint>
#include <memory>
#include "fuzz_common.h"

namespace
{
  std::string b64(const uint8_t *d, size_t n)
  {
    static const char *t
        = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    std::string o;
    size_t i = 0;
    for (; i + 2 < n; i += 3)
      {
        uint32_t v = (d[i] << 16) | (d[i + 1] << 8) | d[i + 2];
        o += t[v >> 18];
        o += t[(v >> 12) & 63];
        o += t[(v >> 6) & 63];
        o += t[v & 63];
      }
    if (i + 1 == n)
      {
        uint32_t v = d[i] << 16;
        o += t[v >> 18];
        o += t[(v >> 12) & 63];
        o += "==";
      }
    else if (i + 2 == n)
      {
        uint32_t v = (d[i] << 16) | (d[i + 1] << 8);
        o += t[v >> 18];
        o += t[(v >> 12) & 63];
        o += t[(v >> 6) & 63];
        o += "=";
      }
    return o;
  }

  deepdetect::Runtime *runtime()
  {
    static std::unique_ptr<deepdetect::Runtime> r = [] {
      auto rt = std::make_unique<deepdetect::Runtime>();
      std::string repo = ddfuzz::base_dir() + "/repo";
      std::filesystem::create_directories(repo);
      rt->create_service(
          "img", "{\"mllib\":\"torch\",\"description\":\"fuzz\",\"type\":"
                 "\"supervised\",\"model\":{\"repository\":\""
                     + repo
                     + "\"},\"parameters\":{\"input\":{\"connector\":"
                       "\"image\",\"width\":32,\"height\":32,\"db\":false},"
                       "\"mllib\":{\"nclasses\":2,\"gpu\":false,\"template\":"
                       "\"resnet18\"}}}");
      return rt;
    }();
    return r.get();
  }
}

extern "C" int LLVMFuzzerInitialize(int *, char ***)
{
  ddfuzz::quiet_env();
  runtime();
  return 0;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
  const std::string w = ddfuzz::fresh_dir();
  const std::string img = w + "/input.img";
  ddfuzz::write_file(img, data, size);
  const std::string params
      = "\"parameters\":{\"input\":{\"width\":32,\"height\":32},"
        "\"output\":{\"best\":1}}";
  runtime()->predict("{\"service\":\"img\"," + params + ",\"data\":[\"" + img
                     + "\"]}");
  runtime()->predict("{\"service\":\"img\"," + params + ",\"data\":[\""
                     + b64(data, size) + "\"]}");
  return 0;
}
