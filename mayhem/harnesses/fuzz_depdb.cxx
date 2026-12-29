// Fuzz build2's depdb (auxiliary dependency database) reader. The input is written to a scratch
// file (rewritten per input, the only state kept across inputs) and opened read-only with the
// library's own depdb class; every line is read, then a second reader uses skip().
#include <cstdio>
#include <cstdlib>
#include <string>
#include <unistd.h>

#include <libbuild2/types.hxx>
#include <libbuild2/utility.hxx>
#include <libbuild2/diagnostics.hxx>
#include <libbuild2/depdb.hxx>

#include "stdin_driver.hxx"

using namespace build2;

static std::string scratch;

extern "C" int
LLVMFuzzerInitialize (int*, char***)
{
  const char* t (::getenv ("TMPDIR"));
  std::string tmpl (std::string (t != nullptr && *t != '\0' ? t : "/tmp") + "/fuzz_depdb_XXXXXX");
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
  static fuzz::null_buf nb;
  static std::streambuf* oc (::getenv ("FUZZ_VERBOSE") ? nullptr : std::cerr.rdbuf (&nb));
  (void) oc;

  FILE* f (std::fopen (scratch.c_str (), "wb"));
  if (f == nullptr)
    return 0;
  if (size != 0)
    std::fwrite (data, 1, size, f);
  std::fclose (f);

  try
  {
    {
      depdb d (path (scratch), true /* read_only */);
      while (d.reading () && d.read () != nullptr)
        ;
    }
    {
      depdb d (path (scratch), true);
      if (d.more () && d.skip ()) // skip() requires the read state (depdb.hxx)
        while (d.reading () && d.read () != nullptr)
          ;
    }
  }
  catch (const failed&)
  {
    // The library's own error for a corrupt/unreadable database.
  }
  return 0;
}
