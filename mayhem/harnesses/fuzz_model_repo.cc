// Model-repository files read back at service setup and prediction time: the input is split on its
// first NUL byte into <repo>/bounds.dat (scaling bounds, parsed by
// CSVInputFileConn::deserialize_bounds) and <repo>/corresp.txt (class correspondences, found by
// TorchModel::read_from_repository and parsed by MLModel::read_corresp_file). No input byte goes
// anywhere else: the CSV the service predicts on is fixed, so every finding is in the reading of
// those two repository files and in the code that uses what they hold (the csvts scaling of the
// fixed CSV with the fuzzed bounds). Both files are what a model repository shipped by someone else
// carries; deepdetect reads them without validation.
#include <deepdetect/runtime.h>
#include <cstdint>
#include <cstring>
#include "fuzz_common.h"

static const char kCsv[] = "output,a,b\n"
                           "0.0,1.0,0.5\n0.8,0.9,0.4\n0.9,0.7,0.3\n0.1,0.2,0.1\n"
                           "-0.7,0.4,0.2\n-1.0,0.8,0.6\n-0.3,0.1,0.9\n0.6,0.3,0.7\n";

extern "C" int LLVMFuzzerInitialize(int *, char ***)
{
  ddfuzz::quiet_env();
  return 0;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
  const std::string w = ddfuzz::fresh_dir();
  const std::string repo = w + "/repo", test = w + "/test";
  const uint8_t *nul
      = static_cast<const uint8_t *>(memchr(data, 0, size));
  const size_t nb = nul ? size_t(nul - data) : size;
  ddfuzz::write_file(repo + "/bounds.dat", data, nb);
  if (nul)
    ddfuzz::write_file(repo + "/corresp.txt", nul + 1, size - nb - 1);
  ddfuzz::write_file(test + "/x.csv",
                     reinterpret_cast<const uint8_t *>(kCsv),
                     sizeof(kCsv) - 1);

  deepdetect::Runtime r;
  r.create_service(
      "s", "{\"mllib\":\"torch\",\"description\":\"fuzz\",\"type\":"
           "\"supervised\",\"model\":{\"repository\":\""
               + repo
               + "\"},\"parameters\":{\"input\":{\"connector\":\"csvts\","
                 "\"label\":[\"output\"],\"scale\":true,"
                 "\"backcast_timesteps\":4,\"forecast_timesteps\":2},"
                 "\"mllib\":{\"template\":\"nbeats\",\"template_params\":{"
                 "\"stackdef\":[\"t2\",\"s\",\"g3\",\"b3\"]},\"loss\":\"L1\""
                 "}}}");
  r.predict("{\"service\":\"s\",\"parameters\":{\"input\":{\"connector\":"
            "\"csvts\",\"scale\":true,\"separator\":\",\","
            "\"backcast_timesteps\":4,\"forecast_timesteps\":2,"
            "\"label\":[\"output\"],\"continuation\":false},"
            "\"output\":{}},\"data\":[\""
            + test + "\"]}");
  r.delete_service("s");
  return 0;
}
