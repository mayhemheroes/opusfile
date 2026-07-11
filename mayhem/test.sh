#!/usr/bin/env bash
#
# opusfile/mayhem/test.sh — GOLDEN-DECODE oracle. opusfile ships no self-contained C unit-test suite
# (no tests/ directory), so we build an additive golden oracle (mayhem/golden_oracle.c) that opens a
# byte-exact known-good OggOpus file via op_open_memory() — the same public API the fuzzer drives —
# and asserts libopusfile parses + decodes it (stereo, >0 samples). A no-op / "return 0" patch to the
# parser, or any decode regression, makes the oracle FAIL. The oracle links the SAME sanitized
# libopusfile.a build.sh produced, so it also runs the golden decode under ASan+UBSan.
#
# Emits a CTRF (ctrf.io) summary. exit 0 iff the oracle passes. Compiles against the libopusfile.a
# that mayhem/build.sh already built (so build.sh must run first).
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${SRC:=$(cd "$(dirname "$0")/.." && pwd)}"
: "${CC:=clang}"
cd "$SRC"

GOLDEN="$SRC/mayhem/opusfile_fuzzer/testsuite/sample.opus"
LIBOPUSFILE="$SRC/.libs/libopusfile.a"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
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

if [ ! -f "$LIBOPUSFILE" ]; then
  echo "missing $LIBOPUSFILE — run mayhem/build.sh first" >&2
  emit_ctrf "opusfile-golden" 0 1 0; exit 2
fi
if [ ! -f "$GOLDEN" ]; then
  echo "missing golden file $GOLDEN" >&2
  emit_ctrf "opusfile-golden" 0 1 0; exit 2
fi

# Resolve the ogg/opus static link line the same way build.sh does.
if [ -e /usr/lib/x86_64-linux-gnu/libopus.a ] || ldconfig -p 2>/dev/null | grep -q 'libopus\.a'; then
  OGGOPUS_LIBS="-l:libopus.a -l:libogg.a"
else
  OGGOPUS_LIBS="-lopus -logg"
fi
INC="-I$SRC -I$SRC/include -I/usr/include/opus -I/usr/include/ogg"

# libopusfile.a was built by build.sh WITH $SANITIZER_FLAGS (+ -fsanitize=fuzzer-no-link for
# coverage), so the oracle must link the matching sanitizer runtimes — otherwise the instrumented
# library's __asan_*/__ubsan_*/__sanitizer_cov_* symbols are undefined at link time. We pass the
# SAME sanitizer flags here; that links ASan+UBSan runtimes (no libFuzzer needed) and runs the
# golden decode under sanitizers — a stronger, still-honest decode oracle.
: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer -g}"
BIN="$SRC/mayhem-build-test/golden_oracle"
mkdir -p "$SRC/mayhem-build-test"
if ! "$CC" $SANITIZER_FLAGS -fsanitize=fuzzer-no-link -O1 -g $INC "$SRC/mayhem/golden_oracle.c" \
       "$LIBOPUSFILE" $OGGOPUS_LIBS -lm -o "$BIN" 2> "$SRC/mayhem-build-test/build.log"; then
  echo "FAIL: could not compile golden oracle" >&2
  cat "$SRC/mayhem-build-test/build.log" >&2
  emit_ctrf "opusfile-golden" 0 1 0; exit 1
fi

echo "=== running golden decode oracle ==="
# Capture stderr (where the oracle prints its result line) so we can assert on the CONTENT,
# not just the exit code.  A sabotaged binary that _exit(0)s immediately produces no output
# and fails both the grep and the explicit content checks below.
ORACLE_OUT="$("$BIN" "$GOLDEN" 2>&1)" ; oracle_rc=$?

# Assert behavior — the oracle must print the known channel count and a positive sample count.
# Pattern: "OK: golden decode chans=2 samples=<N>" where N > 0.
# A neutered (exit 0) binary prints nothing; a wrong-result regression prints different numbers.
# Both must FAIL the oracle.
if [ $oracle_rc -ne 0 ]; then
  echo "golden oracle exited $oracle_rc" >&2
  echo "$ORACLE_OUT" >&2
  emit_ctrf "opusfile-golden" 0 1 0; exit 1
fi

# Grep for the behavior line — must be present and show chans=2.
if ! echo "$ORACLE_OUT" | grep -qE '^OK: golden decode chans=2 samples=[1-9][0-9]*'; then
  echo "FAIL: oracle output did not contain expected behavior line 'OK: golden decode chans=2 samples=<N>'" >&2
  echo "actual output: $ORACLE_OUT" >&2
  emit_ctrf "opusfile-golden" 0 1 0; exit 1
fi

echo "$ORACLE_OUT"
emit_ctrf "opusfile-golden" 1 0 0
