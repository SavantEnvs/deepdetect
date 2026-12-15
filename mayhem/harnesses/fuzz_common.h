// Shared helpers for the deepdetect harnesses: a per-process scratch dir under $TMPDIR, reset for
// every input so each run depends only on its input.
#pragma once
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <string>

namespace ddfuzz
{
  inline const std::string &base_dir()
  {
    static std::string base = [] {
      const char *t = getenv("TMPDIR");
      std::string tmpl = std::string(t && *t ? t : "/tmp") + "/ddfuzzXXXXXX";
      char *d = mkdtemp(tmpl.data());
      return std::string(d ? d : "/tmp");
    }();
    return base;
  }

  // Fresh empty work dir for this input.
  inline std::string fresh_dir()
  {
    std::string w = base_dir() + "/w";
    std::error_code ec;
    std::filesystem::remove_all(w, ec);
    std::filesystem::create_directories(w, ec);
    return w;
  }

  inline void write_file(const std::string &path, const uint8_t *data,
                         size_t size)
  {
    std::filesystem::create_directories(
        std::filesystem::path(path).parent_path());
    std::ofstream f(path, std::ios::binary);
    f.write(reinterpret_cast<const char *>(data), size);
  }

  inline void quiet_env()
  {
    setenv("OMP_NUM_THREADS", "1", 1);
    setenv("MKL_NUM_THREADS", "1", 1);
  }
}
