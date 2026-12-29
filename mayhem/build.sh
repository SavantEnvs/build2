#!/usr/bin/env bash
#
# mayhem/build.sh — build this repo's fuzz harness(es). EDIT per repo.
#
# Runs inside the commit image (mayhem/Dockerfile) as `mayhem` in /mayhem. The base image
# (ghcr.io/savantenvs/base) already exports the build contract — use these, don't redefine:
#   CC, CXX             stock clang / clang++
#   LIB_FUZZING_ENGINE  -fsanitize=fuzzer   (link into each harness that has a LLVMFuzzer entry)
#   SANITIZER_FLAGS     -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
#                       (ASan + UBSan, both set to HALT — so Mayhem catches memory AND UB defects)
#   DEBUG_FLAGS         -g -gdwarf-3   (DWARF debug info — always on for fuzz/standalone builds,
#                       independent of the sanitizer off-switch; DWARF version must be < 4)
#   RUST_DEBUG_FLAGS    -C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3
#                       (thread through RUSTFLAGS on every cargo-fuzz build)
#   GO_DEBUG_FLAGS      -gcflags=all=-N -l
#                       (thread through go build / go-fuzz-build so the linked ELF keeps symbols)
#   SRC                 /mayhem (the repo source)
#
# Contract: build EVERYTHING here — one runnable binary per fuzz harness, AND the project's test
# suite (so mayhem/test.sh only has to RUN it, never compile). Keep it ADDITIVE (build upstream as
# upstream documents; don't edit upstream files). IMPORTANT: build the PROJECT ITSELF with
# $SANITIZER_FLAGS and $DEBUG_FLAGS (not just the harness) so the fuzzed code is instrumented
# AND carries DWARF < 4 symbols — otherwise ASan/UBSan only see the harness, not the library
# you're trying to find bugs in, and backtraces won't resolve project source lines. Build the TEST
# suite with the project's NORMAL flags (a clean, independent build) so test.sh stays an honest
# functional oracle and won't false-fail on benign UB. Leave the test binary/runner where test.sh
# expects it.
set -euo pipefail

# clang rejects SOURCE_DATE_EPOCH='' (empty) — it must be unset or a valid integer.
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

# Build knobs come from the ENVIRONMENT (overridable), with sane defaults — no if-statements,
# just parameter-expansion fallbacks. Default sanitizers are the base's ASan+UBSan (halting); override
# per build via the Dockerfile's `--build-arg SANITIZER_FLAGS="..."`.
# NB: SANITIZER_FLAGS uses `=` (no colon) on purpose — `=` only fills when the var is UNSET, so an
# explicit EMPTY value (`--build-arg SANITIZER_FLAGS=`) is honored and builds with NO sanitizers
# (useful when you want the program's natural crash / full backtrace, not an ASan report). The other
# knobs use `:=` (default on empty too). MAYHEM_JOBS sets build parallelism (falls back to nproc).
: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
# DEBUG_FLAGS carries DWARF debug info INDEPENDENTLY of the sanitizer off-switch (so an empty
# SANITIZER_FLAGS still yields DWARF symbols). DWARF MUST be < 4 (Mayhem triage can't read >=4); clang-19's
# plain `-g` emits DWARF-5, so `-gdwarf-3` is explicit. Apply $DEBUG_FLAGS to the fuzz/harness/standalone
# builds (NOT the test/oracle build). Rust/Go carry the same intent via their language flags below.
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${RUST_DEBUG_FLAGS:=-C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3}"
: "${GO_DEBUG_FLAGS:=-gcflags=all=-N -l}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
# COVERAGE_FLAGS: empty by default → no effect on the normal oracle build. Set it via the Dockerfile's
# `--build-arg COVERAGE_FLAGS="-fprofile-instr-generate -fcoverage-mapping"` to instrument the TEST
# build for source-coverage measurement (how much of the project the test suite actually exercises —
# a quality signal for the oracle; complements the anti-reward-hack sabotage check). APPEND it to the
# test build's compile+link flags in step 3 (NOT the fuzz build); after `test.sh` runs, merge with
# `llvm-profdata` and report with `llvm-cov`. Empty value is honored (`=`, not `:=`).
: "${COVERAGE_FLAGS=}"
export SANITIZER_FLAGS DEBUG_FLAGS RUST_DEBUG_FLAGS GO_DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"

# build2 bootstraps by compiling all of libbuild2 + libbutl in one go (bootstrap.sh); we do the same
# but one object per source (parallel, restartable), twice: sanitized objects for the fuzz harnesses
# and a plain build of the `b` driver for the functional oracle (mayhem/test.sh).
LIBBUTL=/opt/toolchains/deps/libbutl/src
[ -d "$LIBBUTL/libbutl" ] || { echo "libbutl missing at $LIBBUTL" >&2; exit 1; }
# config.guess lives in an unpopulated submodule; the triplet only labels the build host.
HOST="$(uname -m)-linux-gnu"
OUT="$SRC/build-fuzz"            # only *.o / binaries without extension are written here; *.o is gitignored
mkdir -p "$OUT/san" "$OUT/plain"

SRCS=""
for d in libbuild2 libbuild2/script libbuild2/build/script libbuild2/config libbuild2/dist libbuild2/test \
         libbuild2/test/script libbuild2/install libbuild2/bin libbuild2/c libbuild2/cc libbuild2/cxx \
         libbuild2/version libbuild2/in "$LIBBUTL/libbutl" "$LIBBUTL/libbutl/regex"; do
  for f in "$d"/*.cxx; do
    case "$f" in *.test.cxx) continue;; esac
    SRCS="$SRCS $f"
  done
done

# SanCov for the fuzzed code (libFuzzer links the runtime, objects carry the instrumentation).
COV_FLAGS="-fsanitize=fuzzer-no-link"
COMMON="-std=c++17 -O1 -w -pthread -finput-charset=UTF-8 -I$SRC -I$LIBBUTL -DBUILD2_BOOTSTRAP -DBUILD2_HOST_TRIPLET=\"$HOST\""
export COV_FLAGS COMMON SANITIZER_FLAGS DEBUG_FLAGS CXX SRC LIBBUTL

compile_one() {  # <flavor> <src>
  local flavor="$1" src="$2" obj
  obj="$OUT/$flavor/$(echo "${src#$SRC/}" | sed 's|^/opt/toolchains/deps/||; s|/|__|g').o"
  if [ -f "$obj" ] && [ "$obj" -nt "$src" ]; then return 0; fi
  if [ "$flavor" = san ]; then
    $CXX $COMMON $SANITIZER_FLAGS $COV_FLAGS $DEBUG_FLAGS -c "$src" -o "$obj.tmp.o" || return 1
  else
    $CXX $COMMON -c "$src" -o "$obj.tmp.o" || return 1
  fi
  mv "$obj.tmp.o" "$obj"
}
export -f compile_one
export OUT

printf '%s\n' $SRCS | xargs -P "$MAYHEM_JOBS" -I{} bash -c 'compile_one san {}'
SAN_OBJS="$(ls "$OUT"/san/*.o | grep -v '\.tmp\.o$')"

# 2) Harnesses: fuzzer + standalone reproducer each.
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$OUT/standalone_main.o"
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS -c "$SRC/mayhem/lsan_off.cc" -o "$OUT/lsan_off.o"
for h in fuzz_test_script fuzz_build_script fuzz_make_parser fuzz_buildfile fuzz_buildspec fuzz_cc_parser fuzz_depdb; do
  $CXX $COMMON $SANITIZER_FLAGS $COV_FLAGS $DEBUG_FLAGS -I"$SRC/mayhem/harnesses" -c "$SRC/mayhem/harnesses/$h.cxx" -o "$OUT/$h.o"
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$OUT/$h.o" $SAN_OBJS "$OUT/lsan_off.o" -pthread -o "$SRC/$h"
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS "$OUT/$h.o" "$OUT/standalone_main.o" $SAN_OBJS "$OUT/lsan_off.o" -pthread -o "$SRC/$h-standalone"
done

# 3) The `b` driver with NORMAL flags (no sanitizers) for the functional oracle.
printf '%s\n' $SRCS b/b.cxx | xargs -P "$MAYHEM_JOBS" -I{} bash -c 'compile_one plain {}'
$CXX -pthread $(ls "$OUT"/plain/*.o | grep -v '\.tmp\.o$') -o "$OUT/b"

# 4) Upstream's own unit-test drivers (libbuild2/**/*.test.cxx), also with NORMAL flags (no sanitizers),
# linked against the plain libbuild2/libbutl objects (all but the `b` driver's main). test.sh runs each
# with its *.test.testscript files through the `b` built above.
mkdir -p "$OUT/unit"
PLAIN_LIB="$(ls "$OUT"/plain/*.o | grep -v '\.tmp\.o$' | grep -v '/b__b\.cxx\.o$')"
UNITS="$(cd "$SRC" && find libbuild2 -name '*.test.cxx' | sort)"
# The shell script module is not part of the bootstrap build, but its lexer/parser have unit drivers:
# compile its sources (normal flags) into a separate set that only those drivers link.
mkdir -p "$OUT/shell"
SHELL_SRCS="$(ls libbuild2/shell/script/*.cxx | grep -v '\.test\.cxx$')"
printf '%s\n' $SHELL_SRCS | xargs -P "$MAYHEM_JOBS" -I{} bash -c 'compile_one shell {}'
SHELL_LIB="$(ls "$OUT"/shell/*.o | grep -v '\.tmp\.o$')"
export PLAIN_LIB SHELL_LIB
unit_one() {  # <relative path of a *.test.cxx>
  local n; n="$(echo "${1%.cxx}" | sed 's|/|__|g')"
  $CXX $COMMON -c "$SRC/$1" -o "$OUT/unit/$n.o" && \
    $CXX -pthread "$OUT/unit/$n.o" $PLAIN_LIB $(case "$1" in libbuild2/shell/*) echo $SHELL_LIB;; esac) -o "$OUT/unit/$n"
}
export -f unit_one
printf '%s\n' $UNITS | xargs -P "$MAYHEM_JOBS" -I{} bash -c 'unit_one {}'
