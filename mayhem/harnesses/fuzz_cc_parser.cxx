// Fuzz build2's C/C++ translation unit scanner (libbuild2/cc/lexer + parser: module declarations
// and imports), by reusing upstream's libbuild2/cc/parser.test.cxx driver. The driver takes the
// input from a file (argv[1]), so each input is written to one scratch file, rewritten per input.
#define main driver_main
#include <libbuild2/cc/parser.test.cxx>
#undef main

#include <cstdio>
#include <cstring>
#include <string>
#include <unistd.h>

#include "stdin_driver.hxx"

static std::string scratch;

extern "C" int
LLVMFuzzerInitialize (int*, char***)
{
  const char* t (::getenv ("TMPDIR"));
  std::string tmpl (std::string (t != nullptr && *t != '\0' ? t : "/tmp") + "/fuzz_cc_XXXXXX");
  int fd (::mkstemp (&tmpl[0]));
  if (fd < 0)
    return 1;
  ::close (fd);
  scratch = tmpl;
  return 0;
}

extern "C" int
LLVMFuzzerTestOneInput (const uint8_t* data, size_t size)
{
  FILE* f (std::fopen (scratch.c_str (), "wb"));
  if (f == nullptr)
    return 0;
  if (size != 0)
    std::fwrite (data, 1, size, f);
  std::fclose (f);

  char a0[] = "/proc/self/exe";
  std::string p (scratch);
  char* argv[] = {a0, &p[0], nullptr};
  fuzz::run_driver (driver_main, data, size, 2, argv);
  return 0;
}
