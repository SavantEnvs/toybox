#!/usr/bin/env bash
#
# mayhem/build.sh — build toybox (one multicall binary) twice:
#   mayhem/build/fuzz  AFL-instrumented, ASan+UBSan (halting), DWARF 3        -> /mayhem/toybox-afl
#   generated/unstripped, ./toybox  upstream's normal in-tree build (normal flags)      -> used by mayhem/test.sh
# Both use one .config: defconfig plus the toys/pending commands the targets need (awk, tr, vi, bc, diff, xzcat),
# and gzip (default n) so the oracle runs upstream's gzip.test over lib/deflate.c.
# Runs in the commit image as `mayhem` in /mayhem; re-runnable and offline (no dependencies to fetch).
set -euo pipefail

# clang rejects SOURCE_DATE_EPOCH='' (empty) — it must be unset or a valid integer.
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
: "${SRC:=/mayhem}"
export SANITIZER_FLAGS DEBUG_FLAGS CC CXX MAYHEM_JOBS COVERAGE_FLAGS

# Two UBSan checks fire on valid input in deliberate toybox idioms and would abort whole commands under
# halting UBSan, so only those are relaxed (ASan and every other UBSan check stay on and halting):
#  - shift-base: option flags are `1<<31`-style int constants (lib/xwrap.c, lib/lib.c: sed, file, tar, ...)
#  - function:   bsearch()/qsort() comparators take typed pointers (diff.c bcomp), called through
#                `int (*)(const void *, const void *)`
#  - array-bounds: bzcat.c steps `hufGroup->base - 1` / `limit - 1` to skip an always-unused first entry
RELAX="-fno-sanitize=shift-base,function,array-bounds"

cd "$SRC"
BUILD="$SRC/mayhem/build"
FUZZ="$BUILD/fuzz"
mkdir -p "$FUZZ"

# defconfig + the pending commands + gzip; zlib/libcrypto off so toybox's own lib/deflate.c and hashes are used.
configure() {
  local cfg="$1"
  env -u CFLAGS -u LDFLAGS KCONFIG_CONFIG="$cfg" HOSTCC=clang make defconfig >/dev/null
  for k in AWK TR VI BC DIFF XZCAT GZIP; do
    sed -i "s/^# CONFIG_$k is not set/CONFIG_$k=y/" "$cfg"
  done
  sed -i -e 's/^CONFIG_TOYBOX_LIBZ=y/# CONFIG_TOYBOX_LIBZ is not set/' \
         -e 's/^CONFIG_TOYBOX_LIBCRYPTO=y/# CONFIG_TOYBOX_LIBCRYPTO is not set/' "$cfg"
  for k in AWK TR VI BC DIFF XZCAT GZIP BZCAT ZCAT TAR CPIO PATCH READELF FILE SED; do
    grep -q "^CONFIG_$k=y" "$cfg" || { echo "CONFIG_$k is not enabled in $cfg" >&2; exit 1; }
  done
}

# 1) Fuzz build: AFL's clang wrapper over the whole multicall binary, so every command is instrumented.
#    Objects and binary go to mayhem/build/fuzz; generated/ and .config are shared with the oracle build
#    (upstream's sources include "generated/*.h" by that path), which runs second and regenerates them.
#    CLASSIC instrumentation hashes edges into AFL's fixed 64k map (PCGUARD numbers every edge of the
#    multicall binary and runs past the map Mayhem's AFL sees). make.sh probes optional -l libraries with
#    $CC $CFLAGS $LDFLAGS, so the sanitizer flags ride on CFLAGS/LDFLAGS for both compile and link.
configure "$SRC/.config"
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS -c "$SRC/mayhem/lsan_off.cc" -o "$BUILD/lsan_off.o"
# sandbox_shim.c stops fuzzed awk/sed/vi/patch scripts from running programs, writing files or signalling.
$CC $SANITIZER_FLAGS $RELAX $DEBUG_FLAGS -c "$SRC/mayhem/sandbox_shim.c" -o "$BUILD/sandbox_shim.o"
env AFL_LLVM_INSTRUMENT=CLASSIC UNSTRIPPED="$FUZZ/unstripped" OUTNAME="$FUZZ/toybox" NOSTRIP=1 CPUS="$MAYHEM_JOBS" \
    CC="$SRC/mayhem/afl-cc" HOSTCC=clang \
    CFLAGS="$SANITIZER_FLAGS $RELAX $DEBUG_FLAGS" OPTIMIZE="-O1 -fno-strict-aliasing" \
    LDFLAGS="$SANITIZER_FLAGS $RELAX $BUILD/lsan_off.o $BUILD/sandbox_shim.o -ldl" \
    scripts/make.sh
rm -f /mayhem/toybox-afl
cp "$FUZZ/toybox" /mayhem/toybox-afl
chmod 755 /mayhem/toybox-afl

# 1b) /mayhem/toybox-launch: the same objects, with upstream main() renamed so mayhem/toybox_launch.c can
#     set stdin and argv from the input first (vi -s needs a stdin that ends; tr parses argv). The compile
#     and link lines are the ones make.sh just recorded in generated/build.sh for the fuzz build.
#     Same CLASSIC instrumentation: one PCGUARD object would shrink the coverage map AFL reads to its few
#     guards and hide every CLASSIC edge of the rest of the binary.
eval "$(grep -E '^(VERSION|LIBRARIES|BUILD|LINK)=' "$SRC/generated/build.sh")"
export AFL_LLVM_INSTRUMENT=CLASSIC
$BUILD -Dmain=toybox_real_main -c main.c -o "$FUZZ/main_launch.o"
$BUILD -c "$SRC/mayhem/toybox_launch.c" -o "$FUZZ/toybox_launch.o"
objs=$(ls "$FUZZ"/unstripped/obj/*.o | grep -v '/main\.o$')
# shellcheck disable=SC2086
$BUILD "$FUZZ/toybox_launch.o" "$FUZZ/main_launch.o" $objs $LINK -o "$FUZZ/toybox-launch"
rm -f /mayhem/toybox-launch
cp "$FUZZ/toybox-launch" /mayhem/toybox-launch
chmod 755 /mayhem/toybox-launch
unset AFL_LLVM_INSTRUMENT

# 2) Oracle build: upstream's normal in-tree build (generated/, ./toybox, both gitignored), normal flags,
#    same .config.
env -u CFLAGS -u LDFLAGS CFLAGS="$COVERAGE_FLAGS" LDFLAGS="$COVERAGE_FLAGS" CC=clang HOSTCC=clang \
    CPUS="$MAYHEM_JOBS" scripts/make.sh
[ -x "$SRC/toybox" ] || { echo "oracle build produced no ./toybox" >&2; exit 1; }
