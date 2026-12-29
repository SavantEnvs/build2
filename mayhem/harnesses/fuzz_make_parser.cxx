// Fuzz build2's make dependency (.d) file parser, by reusing upstream's
// libbuild2/make-parser.test.cxx driver with stdin = the input.
#define main driver_main
#include <libbuild2/make-parser.test.cxx>
#undef main

#include "stdin_driver.hxx"

extern "C" int
LLVMFuzzerTestOneInput (const uint8_t* data, size_t size)
{
  char a0[] = "/proc/self/exe"; // init() resolves argv[0] on disk
  char* argv[] = {a0, nullptr};
  fuzz::run_driver (driver_main, data, size, 1, argv);
  return 0;
}
