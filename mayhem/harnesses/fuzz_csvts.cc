// CSV time-series input connector (connector "csvts", torch backend, native N-BEATS template).
// The input is the content of a CSV file used as both the training and the test set; the harness
// drives the public in-process API: create_service -> train -> predict -> delete_service.
// Reaches src/csvinputfileconn.cc, src/csvtsinputfileconn.cc, utils/csv_parser,
// backends/torch/torchinputconns.cc (CSVTSTorchInputFileConn), torchdataset.cc and the torchlib
// training loop.
#include <deepdetect/runtime.h>
#include <cstdint>
#include "fuzz_common.h"

extern "C" int LLVMFuzzerInitialize(int *, char ***)
{
  ddfuzz::quiet_env();
  return 0;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
  const std::string w = ddfuzz::fresh_dir();
  const std::string repo = w + "/repo", train = w + "/train",
                    test = w + "/test";
  ddfuzz::write_file(train + "/x.csv", data, size);
  ddfuzz::write_file(test + "/x.csv", data, size);
  std::filesystem::create_directories(repo);

  deepdetect::Runtime r;
  r.create_service(
      "s", "{\"mllib\":\"torch\",\"description\":\"fuzz\",\"type\":"
           "\"supervised\",\"model\":{\"repository\":\""
               + repo
               + "\"},\"parameters\":{\"input\":{\"connector\":\"csvts\","
                 "\"ignore\":[\"output\"],\"backcast_timesteps\":4,"
                 "\"forecast_timesteps\":2},\"mllib\":{\"template\":"
                 "\"nbeats\",\"template_params\":{\"stackdef\":[\"t2\",\"s\","
                 "\"g3\",\"b3\"]},\"loss\":\"L1\"}}}");
  r.train("{\"service\":\"s\",\"async\":false,\"parameters\":{\"input\":{"
          "\"seed\":1,\"shuffle\":true,\"separator\":\",\",\"scale\":true,"
          "\"backcast_timesteps\":4,\"forecast_timesteps\":2,\"ignore\":["
          "\"output\"]},\"mllib\":{\"gpu\":false,\"solver\":{\"iterations\":2,"
          "\"test_interval\":1,\"base_lr\":0.1,\"snapshot\":500,\"test_"
          "initialization\":false,\"solver_type\":\"ADAM\"},\"net\":{\"batch_"
          "size\":2,\"test_batch_size\":2}},\"output\":{\"measure\":[\"L1_all\"]"
          "}},\"data\":[\""
          + train + "\",\"" + test + "\"]}");
  r.predict("{\"service\":\"s\",\"parameters\":{\"input\":{\"connector\":"
            "\"csvts\",\"scale\":true,\"backcast_timesteps\":4,\"forecast_"
            "timesteps\":2,\"ignore\":[\"output\"],\"continuation\":false},"
            "\"output\":{}},\"data\":[\""
            + test + "\"]}");
  r.delete_service("s");
  return 0;
}
