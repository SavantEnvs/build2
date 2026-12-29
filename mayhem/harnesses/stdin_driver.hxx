// Shared helper: run one of build2's own stdin-reading parser test drivers on a fuzz buffer.
#pragma once
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <iostream>
#include <sstream>
#include <streambuf>
#include <string>

namespace fuzz
{
  struct null_buf: std::streambuf
  {
    int overflow (int c) override {return c;}
    std::streamsize xsputn (const char*, std::streamsize n) override {return n;}
  };

  // Feed [data, size) as the driver's stdin, discard its stdout/stderr, call fn(argc, argv).
  template <typename F>
  inline int
  run_driver (F fn, const uint8_t* data, size_t size, int argc, char** argv)
  {
    static null_buf nb;
    static std::streambuf* ocout (::getenv ("FUZZ_VERBOSE") ? nullptr : std::cout.rdbuf (&nb));
    static std::streambuf* ocerr (::getenv ("FUZZ_VERBOSE") ? nullptr : std::cerr.rdbuf (&nb));
    (void) ocout; (void) ocerr;

    std::istringstream is (std::string (reinterpret_cast<const char*> (data), size));
    std::streambuf* old (std::cin.rdbuf (is.rdbuf ()));
    std::cin.clear ();
    int r (fn (argc, argv));
    std::cin.rdbuf (old);
    std::cin.clear ();
    return r;
  }
}
