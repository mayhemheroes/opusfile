#!/usr/bin/env bash
#
# opusfile/mayhem/build.sh — build xiph/opusfile's OSS-Fuzz harness (opusfile_fuzzer) as a sanitized
# libFuzzer target (+ a standalone run-once reproducer).
#
# Fuzzed surface: libopusfile's Ogg-Opus container + decode path. The harness parses an in-memory
# byte buffer as an OggOpus file via op_open_memory(), then walks links/tags/pictures and decodes
# PCM via op_read_stereo() + random-access op_pcm_seek(). Inputs are raw OggOpus files (OggS pages
# carrying OpusHead/OpusTags/audio packets) — NOT a struct encoding.
#
# Deps: libogg + libopus. The commit Dockerfile apt-installs libogg-dev/libopus-dev (as OSS-Fuzz's
# Dockerfile does); we then build the opusfile LIBRARY ITSELF from source WITH $SANITIZER_FLAGS so
# the parser/decoder code (not just the harness) is instrumented. The system ogg/opus static libs
# (from apt) are linked in as-is.
#
# Build contract comes from the org base ENV: CC/CXX/SANITIZER_FLAGS/LIB_FUZZING_ENGINE/SRC/OUT/
# STANDALONE_FUZZ_MAIN. Outputs land in $OUT (=/mayhem).
set -euo pipefail

# clang rejects SOURCE_DATE_EPOCH='' — must be unset or a valid integer.
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

# `=` (not `:=`) for SANITIZER_FLAGS so an explicit empty --build-arg builds with NO sanitizers.
: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer -g}"
# DEBUG_FLAGS: DWARF < 4 required (§6.2 item 10); -gdwarf-3 overrides clang-19's default DWARF-5.
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
export DEBUG_FLAGS
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${SRC:=$(cd "$(dirname "$0")/.." && pwd)}"
: "${OUT:=/mayhem}"
: "${MAYHEM_JOBS:=$(nproc)}"
export SANITIZER_FLAGS CC CXX LIB_FUZZING_ENGINE SRC OUT MAYHEM_JOBS

# Coverage instrumentation for the library so the fuzzer sees opusfile/decoder edges. (The libFuzzer
# target also gets -fsanitize=fuzzer from $LIB_FUZZING_ENGINE; the standalone reproducer does not, so
# build the library with -fsanitize=fuzzer-no-link to keep both link forms working.)
COV="-fsanitize=fuzzer-no-link"

cd "$SRC"

HARNESS_DIR="$SRC/mayhem/harnesses"
mkdir -p "$OUT"

# ── 1) Build libopusfile from source WITH sanitizers (instrument the fuzzed parser) ───────────────
# Use DEPS_CFLAGS/DEPS_LIBS to point at the apt-installed ogg/opus (static .a) and bypass pkg-config
# version quirks. Disable http (no network parse surface) and examples/doc.
export CFLAGS="${CFLAGS:-} $SANITIZER_FLAGS $COV"
export DEPS_CFLAGS="-I/usr/include/opus -I/usr/include/ogg"
# Prefer static system libs; fall back to -lopus -logg if the :static form is unavailable.
if [ -e /usr/lib/x86_64-linux-gnu/libopus.a ] || ldconfig -p 2>/dev/null | grep -q 'libopus\.a'; then
  export DEPS_LIBS="-l:libopus.a -l:libogg.a -lm"
else
  export DEPS_LIBS="-lopus -logg -lm"
fi

./autogen.sh
./configure --enable-static --disable-shared --disable-doc --disable-http --disable-examples \
            --enable-assertions
make -j"$MAYHEM_JOBS"

LIBOPUSFILE="$SRC/.libs/libopusfile.a"
[ -f "$LIBOPUSFILE" ] || { echo "ERROR: $LIBOPUSFILE not built" >&2; exit 1; }

# Resolve the ogg/opus static archive link line for the harness link step.
if [ -e /usr/lib/x86_64-linux-gnu/libopus.a ] || ldconfig -p 2>/dev/null | grep -q 'libopus\.a'; then
  OGGOPUS_LIBS="-l:libopus.a -l:libogg.a"
else
  OGGOPUS_LIBS="-lopus -logg"
fi

INC="-I$SRC -I$SRC/include -I/usr/include/opus -I/usr/include/ogg"

# ── 2) Build the harness twice: libFuzzer (-> $OUT/opusfile_fuzzer) + standalone reproducer ───────
harness=opusfile_fuzzer

# libFuzzer target
$CC $SANITIZER_FLAGS $DEBUG_FLAGS $INC \
    "$HARNESS_DIR/$harness.c" $LIB_FUZZING_ENGINE \
    "$LIBOPUSFILE" $OGGOPUS_LIBS -lm \
    -o "$OUT/$harness"

# standalone reproducer (no libFuzzer runtime; reads one input file)
$CC $SANITIZER_FLAGS $DEBUG_FLAGS $COV $INC \
    "$HARNESS_DIR/$harness.c" "$HARNESS_DIR/${harness}_standalone.c" \
    "$LIBOPUSFILE" $OGGOPUS_LIBS -lm \
    -o "$OUT/$harness-standalone"

echo "built $harness (+ standalone)"
echo "build.sh complete:"
ls -la "$OUT/$harness" "$OUT/$harness-standalone" 2>&1 || true
