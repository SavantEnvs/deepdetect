// Image-list training input on a torch image service (native templates, so no weights are needed).
// The input is a training list file ("<image> <target...>" per line, or "<image> <text>" for OCR),
// used as both the train and the test set. The first byte picks the service: classification
// (resnet18), regression (resnet18, regression:true) or OCR/CTC (crnn). Reaches
// backends/torch/torchinputconns.cc (read_image_list / read_image_text), torchdataset.cc
// (add_image_file / add_image_text_file, batching), the image data augmentation and the torchlib
// training loop.
//
// Image paths in the list are made relative to a per-input work dir holding two small images
// (a.bmp, b.bmp), so the fuzzer can name them without absolute paths or network URIs.
#include <deepdetect/runtime.h>
#include <cstdint>
#include <sstream>
#include "fuzz_common.h"

namespace
{
  const uint8_t kBmp[] = { 0x42,0x4d,0x66,0x0,0x0,0x0,0x0,0x0,0x0,0x0,0x36,0x0,0x0,0x0,0x28,0x0,0x0,0x0,0x4,0x0,0x0,0x0,0x4,0x0,0x0,0x0,0x1,0x0,0x18,0x0,0x0,0x0,0x0,0x0,0x30,0x0,0x0,0x0,0x13,0xb,0x0,0x0,0x13,0xb,0x0,0x0,0x0,0x0,0x0,0x0,0x0,0x0,0x0,0x0,0xa,0x14,0x1e,0xa,0x14,0x1e,0xa,0x14,0x1e,0xa,0x14,0x1e,0xa,0x14,0x1e,0xa,0x14,0x1e,0xa,0x14,0x1e,0xa,0x14,0x1e,0xa,0x14,0x1e,0xa,0x14,0x1e,0xa,0x14,0x1e,0xa,0x14,0x1e,0xa,0x14,0x1e,0xa,0x14,0x1e,0xa,0x14,0x1e,0xa,0x14,0x1e };

  std::string rebase_list(const std::string &w, const std::string &in)
  {
    std::istringstream is(in);
    std::string line, out;
    while (std::getline(is, line))
      out += w + "/" + line + "\n";
    return out;
  }
}

extern "C" int LLVMFuzzerInitialize(int *, char ***)
{
  ddfuzz::quiet_env();
  return 0;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
  if (size < 1)
    return 0;
  const int mode = data[0] % 3;
  const std::string w = ddfuzz::fresh_dir();
  const std::string repo = w + "/repo";
  std::filesystem::create_directories(repo);
  ddfuzz::write_file(w + "/a.bmp", kBmp, sizeof(kBmp));
  ddfuzz::write_file(w + "/b.bmp", kBmp, sizeof(kBmp));
  const std::string list = rebase_list(
      w, std::string(reinterpret_cast<const char *>(data + 1), size - 1));
  const std::string lf = w + "/list.txt";
  ddfuzz::write_file(lf, reinterpret_cast<const uint8_t *>(list.data()),
                     list.size());

  std::string input, mllib;
  if (mode == 0)
    {
      input = "\"width\":16,\"height\":16";
      mllib = "\"template\":\"resnet18\",\"nclasses\":3";
    }
  else if (mode == 1)
    {
      input = "\"width\":16,\"height\":16";
      mllib = "\"template\":\"resnet18\",\"regression\":true,\"ntargets\":2,"
              "\"loss\":\"L2\"";
    }
  else
    {
      input = "\"width\":32,\"height\":16,\"ctc\":true";
      mllib = "\"template\":\"crnn\",\"timesteps\":8";
    }

  deepdetect::Runtime r;
  r.create_service(
      "s", "{\"mllib\":\"torch\",\"description\":\"fuzz\",\"type\":"
           "\"supervised\",\"model\":{\"repository\":\""
               + repo
               + "\"},\"parameters\":{\"input\":{\"connector\":\"image\","
                 "\"db\":false,"
               + input + "},\"mllib\":{\"gpu\":false," + mllib + "}}}");
  r.train("{\"service\":\"s\",\"async\":false,\"parameters\":{\"input\":{"
          "\"seed\":1,\"db\":false,\"shuffle\":false},\"mllib\":{\"solver\":{"
          "\"iterations\":1,\"test_interval\":1,\"base_lr\":0.001,"
          "\"solver_type\":\"ADAM\",\"test_initialization\":false},\"net\":{"
          "\"batch_size\":2,\"test_batch_size\":2}},\"output\":{\"measure\":["
          + std::string(mode == 1 ? "\"eucll\"" : "\"acc\"")
          + "]}},\"data\":[\"" + lf + "\",\"" + lf + "\"]}");
  r.delete_service("s");
  return 0;
}
