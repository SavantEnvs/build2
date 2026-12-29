#!/usr/bin/env bash
#
# mayhem/test.sh — RUN this repo's OWN functional test suite (already built by mayhem/build.sh).
# exit 0 = pass. EDIT per repo. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

B="$SRC/build-fuzz/b"
[ -x "$B" ] || { echo "missing $B (mayhem/build.sh should have built it)" >&2; emit_ctrf build2-load 0 1 0; exit 1; }

# Known-answer tests: load a tiny project with the real `b` driver (normal, unsanitized build) and
# compare what the buildfile prints to golden values.
passed=0; failed=0
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT

mkproj() {  # <dir> ; reads buildfile text from stdin
  mkdir -p "$1/build"; echo "project = fuzz" > "$1/build/bootstrap.build"; cat > "$1/buildfile"
}
check() {  # <name> <expected> <actual>
  if [ "$2" == "$3" ]; then passed=$((passed+1)); else failed=$((failed+1)); echo "FAIL $1: expected [$2] got [$3]" >&2; fi
}

mkproj "$W/p1" <<'EOF'
x = foo
print $regex.replace($x, "o+", "0")
y = foo bar baz
print $size($y)
print $path.leaf(a/b/c.txt)
print $project
z = $x-($y[1])
print $z
if ($size($y) == 3)
  print three
else
  print other
EOF
out="$(cd "$W/p1" && "$B" -j 1 --no-default-options noop 2>&1)"; rc=$?
check "buildfile-output" $'f0\n3\nc.txt\nfuzz\nfoo-bar\nthree' "$out"
check "buildfile-exit" 0 "$rc"

mkproj "$W/p2" <<'EOF'
print $path.leaf(x/y)
print $nosuchfunction(1)
EOF
out="$(cd "$W/p2" && "$B" -j 1 --no-default-options noop 2>&1)"; rc=$?
check "buildfile-error-exit" 1 "$rc"
check "buildfile-error-message" 'buildfile:2:8: error: unmatched call to nosuchfunction(<untyped>)' "$(echo "$out" | grep error: | head -1)"

mkproj "$W/p3" <<'EOF'
a = 1 2 3
print ($a[1])
EOF
out="$(cd "$W/p3" && "$B" -j 1 --no-default-options noop 2>&1)"; rc=$?
check "subscript" "2" "$out"


# --- Upstream's own tests, run with the bootstrap `b` (the only build system binary in the image) ---
# (1) Unit-test drivers libbuild2/**/*.test.cxx (built by build.sh without sanitizers), each run through
#     `b test` with its *.test.testscript files, exactly as libbuild2/buildfile wires them. Counted per driver.
UNIT="$SRC/build-fuzz/unit"
n_units=0
for cxx in $(cd "$SRC" && find libbuild2 -name '*.test.cxx' | sort); do
  d="$(dirname "$cxx")"; base="$(basename "$cxx" .test.cxx)"
  bin="$UNIT/$(echo "${cxx%.cxx}" | sed 's|/|__|g')"
  [ -x "$bin" ] || { echo "missing unit driver $bin (build.sh bug)" >&2; failed=$((failed+1)); continue; }
  U="$W/unit-$n_units"; n_units=$((n_units+1)); mkdir -p "$U/build"
  cp "$bin" "$U/$base.test"
  scripts=""
  for ts in "$SRC/$d/$base".test.testscript "$SRC/$d/$base"+*.test.testscript; do
    [ -f "$ts" ] || continue
    cp "$ts" "$U/$(basename "$ts")"; scripts="$scripts testscript{$(basename "$ts" .testscript)...}"
  done
  if [ -z "$scripts" ]; then   # self-checking driver without testscripts (asserts internally)
    if (cd "$U" && timeout 300 ./"$base.test" >/dev/null 2>&1 </dev/null); then passed=$((passed+1)); else failed=$((failed+1)); echo "FAIL unit $cxx" >&2; fi
    continue
  fi
  printf 'project = unit\nusing config\nusing test\n' > "$U/build/bootstrap.build"
  : > "$U/build/root.build"
  printf 'exe{*.test}: test = true\n./: exe{%s.test...}: %s\n' "$base" "$scripts" > "$U/buildfile"
  if uout="$(cd "$U" && timeout 600 "$B" -j "$MAYHEM_JOBS" "test(./)" 2>&1)"; then passed=$((passed+1)); else failed=$((failed+1)); echo "FAIL unit $cxx: $uout" | head -20 >&2; fi
done

# (2) tests/: upstream's functional testscripts, one count per test directory. tests/build/root.build imports
#     the build system under test through `--build2-metadata`, which the bootstrap `b` cannot answer, so a
#     scratch copy points `$b` straight at it (and drops `using version`, which needs a manifest).
#     Not run: directories whose scripts need what the bootstrap `b` lacks (json, bash and ad hoc C++ recipes
#     are disabled in a bootstrap build) or that build against libbuild2/libbutl as installed libraries
#     (tests/libbuild2, tests/test/simple/generated): bash cc/predefs function/builtin function/json
#     recipe/cxx type/json libbuild2 test/simple/generated.
T="$W/tests"; cp -r "$SRC/tests" "$T"
sed -i '/using version/d' "$T/build/bootstrap.build"
sed -i -e "s|^import! \\[metadata\\] b = .*|b = exe{$B}|" -e 's|^static = .*|static = false|' "$T/build/root.build"
skipped=0
for d in $(cd "$T" && find . -name testscript -printf '%h\n' | sort); do
  case "$d" in ./bash|./cc/predefs|./function/builtin|./function/json|./recipe/cxx|./type/json|./libbuild2|./test/simple/generated) skipped=$((skipped+1)); continue;; esac
  if tout="$(cd "$T" && timeout 600 "$B" -j "$MAYHEM_JOBS" config.cxx="${CXX:-clang++}" "test($d/)" 2>&1)"; then passed=$((passed+1)); else failed=$((failed+1)); echo "FAIL tests/$d: $tout" | head -20 >&2; fi
done

emit_ctrf "build2-test" "$passed" "$failed" "$skipped"
