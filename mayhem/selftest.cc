// Functional self-test of deepdetect's public in-process API (deepdetect::Runtime), used by
// mayhem/test.sh. Known-answer checks: service creation/training/prediction status codes, the
// min/max scaling bounds the CSV connector computes from a known CSV, and error handling of a
// malformed request. Prints one "PASS <name>" / "FAIL <name>" line per check.
#include <deepdetect/runtime.h>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>

static int g_fail = 0;
static void check(bool ok, const std::string &name, const std::string &info)
{
  std::cout << (ok ? "PASS " : "FAIL ") << name << std::endl;
  if (!ok)
    {
      ++g_fail;
      std::cout << "  got: " << info.substr(0, 400) << std::endl;
    }
}
static bool has(const std::string &s, const std::string &sub)
{
  return s.find(sub) != std::string::npos;
}

int main()
{
  setenv("OMP_NUM_THREADS", "1", 1);
  namespace fs = std::filesystem;
  const char *t = getenv("TMPDIR");
  std::string tmpl = std::string(t && *t ? t : "/tmp") + "/ddselftestXXXXXX";
  std::string w = mkdtemp(tmpl.data());
  std::string repo = w + "/repo", train = w + "/train", test = w + "/test";
  fs::create_directories(repo);
  fs::create_directories(train);
  fs::create_directories(test);
  for (auto d : { train, test })
    {
      std::ofstream f(d + "/x.csv");
      f << "x,output\n";
      for (int i = 0; i < 40; ++i)
        f << (2 * i + 1) << ",0\n";
    }

  deepdetect::Runtime r;
  std::string c = r.create_service(
      "s", "{\"mllib\":\"torch\",\"description\":\"t\",\"type\":"
           "\"supervised\",\"model\":{\"repository\":\""
               + repo
               + "\"},\"parameters\":{\"input\":{\"connector\":\"csvts\","
                 "\"ignore\":[\"output\"],\"backcast_timesteps\":4,"
                 "\"forecast_timesteps\":2},\"mllib\":{\"template\":"
                 "\"nbeats\",\"template_params\":{\"stackdef\":[\"t2\",\"s\","
                 "\"g3\",\"b3\"]},\"loss\":\"L1\"}}}");
  check(has(c, "\"code\":201"), "create_service_csvts", c);

  std::string tr = r.train(
      "{\"service\":\"s\",\"async\":false,\"parameters\":{\"input\":{"
      "\"seed\":1,\"shuffle\":true,\"separator\":\",\",\"scale\":true,"
      "\"backcast_timesteps\":4,\"forecast_timesteps\":2,\"ignore\":["
      "\"output\"]},\"mllib\":{\"gpu\":false,\"solver\":{\"iterations\":2,"
      "\"test_interval\":1,\"base_lr\":0.1,\"snapshot\":500,\"test_"
      "initialization\":false,\"solver_type\":\"ADAM\"},\"net\":{\"batch_"
      "size\":2,\"test_batch_size\":2}},\"output\":{\"measure\":[\"L1_all\"]"
      "}},\"data\":[\""
      + train + "\",\"" + test + "\"]}");
  check(has(tr, "\"code\":201") || has(tr, "\"code\":200"), "train_csvts",
        tr);

  std::string bounds;
  {
    std::ifstream f(repo + "/bounds.dat");
    std::stringstream ss;
    ss << f.rdbuf();
    bounds = ss.str();
  }
  check(has(bounds, "ncols: "),
        "bounds_shape", bounds);
  check(has(bounds, "79") && !has(bounds, "81"), "bounds_max_values", bounds);

  std::string p = r.predict(
      "{\"service\":\"s\",\"parameters\":{\"input\":{\"connector\":\"csvts\","
      "\"scale\":true,\"backcast_timesteps\":4,\"forecast_timesteps\":2,"
      "\"ignore\":[\"output\"],\"continuation\":false},\"output\":{}},"
      "\"data\":[\""
      + test + "\"]}");
  check(has(p, "\"code\":200") && has(p, "\"series\""), "predict_csvts", p);

  std::string bad = r.predict("{\"service\":\"s\",\"data\":[");
  check(has(bad, "\"code\":400"), "malformed_request_rejected", bad);

  std::string nos = r.predict("{\"service\":\"nosuch\",\"data\":[\"x\"]}");
  check(has(nos, "\"code\":404"), "unknown_service_404", nos);

  std::string d = r.delete_service("s");
  check(has(d, "\"code\":200"), "delete_service", d);

  fs::remove_all(w);
  return g_fail ? 1 : 0;
}
