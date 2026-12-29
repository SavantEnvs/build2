// Fuzz the `b` command-line buildspec grammar (parser::parse_buildspec), e.g. `update(dir/exe{x})`.
#include <sstream>
#include <iostream>

#include <libbuild2/types.hxx>
#include <libbuild2/utility.hxx>
#include <libbuild2/parser.hxx>
#include <libbuild2/context.hxx>
#include <libbuild2/scheduler.hxx>
#include <libbuild2/file-cache.hxx>
#include <libbuild2/diagnostics.hxx>

#include "stdin_driver.hxx"

using namespace build2;

extern "C" int
LLVMFuzzerInitialize (int*, char*** argv)
{
  init_diag (1);
  init (nullptr, (*argv)[0], true);
  return 0;
}

extern "C" int
LLVMFuzzerTestOneInput (const uint8_t* data, size_t size)
{
  static fuzz::null_buf nb;
  static std::streambuf* o1 (std::cout.rdbuf (&nb));
  static std::streambuf* o2 (std::cerr.rdbuf (&nb));
  (void) o1; (void) o2;

  scheduler sched (1);
  global_mutexes mutexes (1);
  file_cache fcache (true);
  context ctx (sched, mutexes, fcache);

  try
  {
    std::istringstream is (std::string (reinterpret_cast<const char*> (data), size));
    parser p (ctx);
    p.parse_buildspec (is, path_name ("<buildspec>"));
  }
  catch (const failed&)
  {
  }
  return 0;
}
