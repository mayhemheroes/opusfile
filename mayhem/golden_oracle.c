/* opusfile/mayhem/golden_oracle.c — GOLDEN-DECODE oracle for mayhem/test.sh.
 *
 * Opens a known-good OggOpus file (mayhem/testsuite/opusfile_fuzzer/sample.opus) via the SAME
 * public API the fuzzer drives (op_open_memory) and asserts that libopusfile actually parses the
 * container AND decodes audio:
 *   - op_open_memory() succeeds (valid OggOpus is accepted)
 *   - op_channel_count() == 2 (the sample is stereo)
 *   - op_read_stereo() yields a strictly positive total number of samples
 *
 * This is a real decode assertion on a byte-exact golden file, so a no-op / "return 0" patch to the
 * parser (or any regression that breaks decode) makes the oracle FAIL. exit 0 iff all asserts hold.
 */
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include "config.h"
#include "opusfile.h"

int main(int argc, char **argv) {
  const char *path = (argc > 1) ? argv[1]
                                : "mayhem/testsuite/opusfile_fuzzer/sample.opus";
  FILE *f = fopen(path, "rb");
  if (!f) { fprintf(stderr, "FAIL: cannot open %s\n", path); return 2; }
  fseek(f, 0, SEEK_END);
  long n = ftell(f);
  fseek(f, 0, SEEK_SET);
  if (n <= 0) { fprintf(stderr, "FAIL: empty golden file\n"); fclose(f); return 2; }
  uint8_t *buf = (uint8_t *)malloc((size_t)n);
  if (!buf) { fclose(f); return 2; }
  if (fread(buf, (size_t)n, 1, f) != 1) {
    fprintf(stderr, "FAIL: read %s\n", path); free(buf); fclose(f); return 2;
  }
  fclose(f);

  int err = 0;
  OggOpusFile *of = op_open_memory(buf, (size_t)n, &err);
  if (!of || err != 0) {
    fprintf(stderr, "FAIL: op_open_memory returned err=%d on golden file\n", err);
    free(buf);
    return 1;
  }

  int chans = op_channel_count(of, -1);
  if (chans != 2) {
    fprintf(stderr, "FAIL: expected stereo (2 channels), got %d\n", chans);
    op_free(of); free(buf); return 1;
  }

  const int pcm_size = 120 * 48 * 2;
  opus_int16 pcm[120 * 48 * 2];
  long long total = 0;
  for (;;) {
    int r = op_read_stereo(of, pcm, pcm_size);
    if (r < 0) { fprintf(stderr, "FAIL: op_read_stereo error %d\n", r);
                 op_free(of); free(buf); return 1; }
    if (r == 0) break;
    total += r;
  }

  op_free(of);
  free(buf);

  if (total <= 0) {
    fprintf(stderr, "FAIL: decoded 0 samples from golden file\n");
    return 1;
  }

  fprintf(stderr, "OK: golden decode chans=%d samples=%lld\n", chans, total);
  return 0;
}
