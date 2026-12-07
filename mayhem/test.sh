#!/usr/bin/env bash
#
# mayhem/test.sh — RUN toybox's OWN functional test suite (scripts/test.sh + tests/*.test) against the
# normal-flags ./toybox that mayhem/build.sh built. exit 0 = pass. PATCH-grade oracle: after an agent
# patches the source, the grader rebuilds (build.sh) then runs this.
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

# Upstream's own suite, as upstream CI runs it (`make tests` = plain scripts/test.sh): every executable
# tests/*.test, each case a known-answer diff of the command's output (PASS:/FAIL:/SKIP: lines), against
# symlinks to ./toybox in generated/testdir. Cases upstream marks root-only or disabled commands report SKIP.
#
# Second pass: the mode-644 test files (which a no-argument run skips) of commands this build enables and
# whose cases are deterministic in the container. Naming a file runs it regardless of its mode.
#   awk bc diff vi gzip: the fuzzed parsers and lib/deflate.c (gzip is enabled in build.sh).
#   date dd test xargs: defconfig commands sharing lib/.
# Mode-644 files NOT run, and why:
#   lsattr            needs ext2-style inode flags; on the container's overlay fs the ioctl fails (ENOTTY).
#   setfattr          checks its result with getfattr, a toys/pending command this build does not enable.
#   mount             bind mounts need root (CAP_SYS_ADMIN).
#   renice            negative nice values need root (CAP_SYS_NICE).
#   modinfo           the container has no kernel modules (no /lib/modules); upstream's file only SKIPs.
#   kill killall pgrep pidof pkill  match against the live process table, which differs per host.
#   getfattr man more sh            not enabled by this build's .config (the run would only print SKIP).
EXTRA="awk bc diff vi gzip date dd test xargs"
# Cases expected to fail in this build, counted as skipped (exact names):
#   "gzip -1 vs -9": with CONFIG_TOYBOX_LIBZ off (so the fuzzed zcat uses toybox's own lib/deflate.c),
#   gzip's compressor only stores blocks (lib/deflate.c "TODO: actually compress!"), so -1 and -9 output
#   has the same size.
XFAIL='^FAIL: gzip -1 vs -9$'
[ -x "$SRC/toybox" ] || { echo "missing $SRC/toybox — mayhem/build.sh did not build it" >&2; emit_ctrf toybox-test.sh 0 1 0; exit 1; }

LOG="$SRC/generated/mayhem-test.log"
mkdir -p "$SRC/generated"
rm -rf "$SRC/generated/testdir" && mkdir -p "$SRC/generated/testdir/testdir"
# Some awk cases print $USER; the image has no login session to set it.
export USER="${USER:-$(id -un)}"
{
  PREFIX="$SRC/generated/testdir" scripts/install.sh --symlink --force || echo "FAIL: install.sh"
  NOREBUILD=1 VERBOSE=all scripts/test.sh
  NOREBUILD=1 VERBOSE=all scripts/test.sh $EXTRA
} > "$LOG" 2>&1

passed=$(grep -ac '^PASS: ' "$LOG")
xfail=$(grep -acE "$XFAIL" "$LOG")
failed=$(( $(grep -ac '^FAIL: ' "$LOG") - xfail ))
skipped=$(( $(grep -ac '^SKIP: ' "$LOG") + xfail ))
grep -a '^FAIL: ' "$LOG" | grep -avE "$XFAIL" >&2

# Anything short of a real run of the suite is a failure, not a pass of zero tests (~2000 cases pass).
if [ "$passed" -lt 1900 ]; then
  echo "only $passed tests passed — the suite did not run (see $LOG)" >&2
  tail -20 "$LOG" >&2
  failed=$((failed + 1))
fi
emit_ctrf toybox-test.sh "$passed" "$failed" "$skipped"
