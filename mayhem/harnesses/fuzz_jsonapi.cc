// JSON API bodies through the public in-process API (deepdetect::Runtime): the input is split on
// NUL bytes into a create_service body, a predict body and a train body. Reaches src/jsonapi.cc
// (rapidjson parsing, dispatch), the oatpp DTO deserialization (src/dto/*), apidata.cc and the
// service/backend/connector initialisation and parameter validation.
//
// Harness-enforced constraints (state isolation, not input validity): the service's model
// repository is always replaced by a fresh scratch dir (a fuzzed path could write anywhere), train
// always runs synchronously, and solver iterations are capped at 2 (a fuzzed iteration count would
// only make one input train for hours). Inputs that are not JSON objects are passed unchanged.
#include <deepdetect/runtime.h>
#include <rapidjson/document.h>
#include <rapidjson/stringbuffer.h>
#include <rapidjson/writer.h>
#include <cstdint>
#include <vector>
#include "fuzz_common.h"

namespace
{
  std::string dump(const rapidjson::Document &d)
  {
    rapidjson::StringBuffer sb;
    rapidjson::Writer<rapidjson::StringBuffer> w(sb);
    d.Accept(w);
    return sb.GetString();
  }

  std::string fix_create(const std::string &in, const std::string &repo)
  {
    rapidjson::Document d;
    d.Parse(in.c_str(), in.size());
    if (d.HasParseError() || !d.IsObject())
      return in;
    auto &a = d.GetAllocator();
    if (d.HasMember("model"))
      d.RemoveMember("model");
    rapidjson::Value m(rapidjson::kObjectType);
    m.AddMember("repository", rapidjson::Value(repo.c_str(), a), a);
    m.AddMember("create_repository", true, a);
    d.AddMember("model", m, a);
    return dump(d);
  }

  std::string fix_train(const std::string &in)
  {
    rapidjson::Document d;
    d.Parse(in.c_str(), in.size());
    if (d.HasParseError() || !d.IsObject())
      return in;
    auto &a = d.GetAllocator();
    if (d.HasMember("async"))
      d.RemoveMember("async");
    d.AddMember("async", false, a);
    if (d.HasMember("parameters") && d["parameters"].IsObject()
        && d["parameters"].HasMember("mllib")
        && d["parameters"]["mllib"].IsObject()
        && d["parameters"]["mllib"].HasMember("solver")
        && d["parameters"]["mllib"]["solver"].IsObject())
      {
        auto &s = d["parameters"]["mllib"]["solver"];
        if (s.HasMember("iterations"))
          s.RemoveMember("iterations");
        s.AddMember("iterations", 2, a);
      }
    return dump(d);
  }
}

extern "C" int LLVMFuzzerInitialize(int *, char ***)
{
  ddfuzz::quiet_env();
  return 0;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
  std::vector<std::string> parts(3);
  size_t p = 0;
  for (size_t i = 0; i < size; ++i)
    {
      if (data[i] == 0 && p < 2)
        ++p;
      else
        parts[p].push_back(static_cast<char>(data[i]));
    }
  const std::string w = ddfuzz::fresh_dir();
  const std::string repo = w + "/repo";

  deepdetect::Runtime r;
  r.create_service("s", fix_create(parts[0], repo));
  r.predict(parts[1]);
  r.train(fix_train(parts[2]));
  r.delete_service("s");
  return 0;
}
