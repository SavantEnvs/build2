// Fuzz the buildfile parser (libbuild2/parser.cxx: parse_buildfile) with the real lexer, variable
// expansion, evaluation contexts, ad hoc recipes and the built-in function library, in a temporary
// root scope of a fresh build context (cf. upstream's libbuild2/function.test.cxx).
//
// The `$process.*` functions run external programs and so are disabled (emptied) in the context's
// function map: a fuzzed buildfile must not be able to execute commands.
#include <fstream>
#include <sstream>
#include <cstdlib>
#include <sys/stat.h>
#include <iostream>

#include <libbuild2/types.hxx>
#include <libbuild2/utility.hxx>
#include <libbuild2/scope.hxx>
#include <libbuild2/parser.hxx>
#include <libbuild2/context.hxx>
#include <libbuild2/function.hxx>
#include <libbuild2/scheduler.hxx>
#include <libbuild2/file-cache.hxx>
#include <libbuild2/diagnostics.hxx>
#include <libbuild2/file.hxx>

#include "stdin_driver.hxx"

using namespace build2;

namespace
{
  struct env
  {
    scheduler sched;
    global_mutexes mutexes;
    file_cache fcache;
    context ctx;

    env ()
        : sched (1), mutexes (1), fcache (true), ctx (sched, mutexes, fcache)
    {
      for (auto& p: ctx.functions)
        if (p.first.compare (0, 8, "process.") == 0)
          p.second.clear ();
    }
  };
}

namespace
{
  dir_path project_dir;
}

extern "C" int
LLVMFuzzerInitialize (int*, char***)
{
  init_diag (1);
  init (nullptr, "/proc/self/exe", true); // init() resolves argv[0] on disk.

  // A minimal project on disk, created once and never modified afterwards (so an input's result
  // depends only on that input): build/bootstrap.build is all load_project() needs.
  const char* t (::getenv ("TMPDIR"));
  std::string d (std::string (t != nullptr && *t != '\0' ? t : "/tmp") + "/build2-fuzz.XXXXXX");
  if (mkdtemp (&d[0]) == nullptr || mkdir ((d + "/build").c_str (), 0755) != 0)
    return 1;
  {
    std::ofstream f (d + "/build/bootstrap.build");
    f << "project = fuzz\n";
  }
  project_dir = dir_path (d + "/");
  return 0;
}

extern "C" int
LLVMFuzzerTestOneInput (const uint8_t* data, size_t size)
{
  static fuzz::null_buf nb;
  static std::streambuf* o1 (std::cout.rdbuf (&nb));
  static std::streambuf* o2 (std::cerr.rdbuf (&nb));
  (void) o1; (void) o2;

  // A fresh context per input so that no state (variables, targets) leaks between inputs.
  env e;

  try
  {
    std::istringstream is (std::string (reinterpret_cast<const char*> (data), size));

    // Bootstrap the project, then parse the input as its buildfile in the project's root scope.
    load_project (e.ctx, project_dir, project_dir, false /* forwarded */, false /* load */,
                  [&] (scope& rs)
                  {
                    parser p (e.ctx);
                    p.parse_buildfile (is, path_name ("buildfile"), &rs, rs);
                  });
  }
  catch (const failed&)
  {
  }
  return 0;
}
