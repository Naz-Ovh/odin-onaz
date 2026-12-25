/* Reference benchmark for the official BLAKE3 C implementation.
 * Build against blake3 1.8.9 (SHA-256 pinned in README.md) into
 * build/bench_blake3/. Not used by the library. */
#define _POSIX_C_SOURCE 200809L
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "blake3.h"

#ifndef REF_LABEL
#define REF_LABEL "blake3_c"
#endif

#define STREAM_PIECE (64 * 1024)

static uint64_t sink;

static uint64_t now_ns(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

static void fill_data(uint8_t *buf, size_t n, uint32_t seed) {
  uint32_t x = seed ? seed : 1u;
  for (size_t i = 0; i < n; i++) {
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    buf[i] = (uint8_t)(x >> 24);
  }
}

static uint64_t run_ops(const uint8_t *data, size_t len, int stream, int ops) {
  uint64_t s = 0;
  uint8_t out[BLAKE3_OUT_LEN];
  blake3_hasher h;
  if (stream) {
    for (int i = 0; i < ops; i++) {
      blake3_hasher_init(&h);
      size_t off = 0;
      while (off < len) {
        size_t piece = len - off;
        if (piece > STREAM_PIECE) piece = STREAM_PIECE;
        blake3_hasher_update(&h, data + off, piece);
        off += piece;
      }
      blake3_hasher_finalize(&h, out, BLAKE3_OUT_LEN);
      s += (uint64_t)out[0] | ((uint64_t)out[7] << 8) |
           ((uint64_t)out[19] << 16) | ((uint64_t)out[31] << 24);
    }
  } else {
    for (int i = 0; i < ops; i++) {
      blake3_hasher_init(&h);
      blake3_hasher_update(&h, data, len);
      blake3_hasher_finalize(&h, out, BLAKE3_OUT_LEN);
      s += (uint64_t)out[0] | ((uint64_t)out[7] << 8) |
           ((uint64_t)out[19] << 16) | ((uint64_t)out[31] << 24);
    }
  }
  return s;
}

static void bench_row(const uint8_t *data, size_t len, int stream) {
  const char *mode = stream ? "stream" : "oneshot";
  uint64_t w0 = now_ns();
  sink ^= run_ops(data, len, stream, 1);
  uint64_t ns_one = now_ns() - w0;
  if (ns_one == 0) ns_one = 1;
  uint64_t target = 120000000ull;
  int ops = (int)(target / ns_one);
  if (ops < 1) ops = 1;
  if (ops > 20000000) ops = 20000000;
  uint64_t t0 = now_ns();
  uint64_t s = run_ops(data, len, stream, ops);
  uint64_t elapsed = now_ns() - t0;
  double ns_op = (double)elapsed / (double)ops;
  double gbps = ns_op > 0 ? (double)len / ns_op : 0.0;
  sink ^= s;
  printf("%-14s %-7s %9zu %11.2f %9.3f\n", REF_LABEL, mode, len, ns_op,
         gbps);
}

int main(int argc, char **argv) {
  static const size_t sizes[] = {0,      64,        1024,     8 * 1024,
                                 64 * 1024, 1 << 20, 16 << 20};
  long size = -1;
  int ops = -1;
  int stream = -1;
  for (int i = 1; i < argc; i++) {
    if (strcmp(argv[i], "--size") == 0 && i + 1 < argc) {
      size = strtol(argv[++i], NULL, 10);
    } else if (strcmp(argv[i], "--ops") == 0 && i + 1 < argc) {
      ops = (int)strtol(argv[++i], NULL, 10);
    } else if (strcmp(argv[i], "--mode") == 0 && i + 1 < argc) {
      i++;
      if (strcmp(argv[i], "stream") == 0) stream = 1;
      else if (strcmp(argv[i], "oneshot") == 0) stream = 0;
    }
  }
  size_t max_size = 16u << 20;
  if (size > (long)max_size) max_size = (size_t)size;
  if (ops >= 0) {
    if (size < 0) size = 1024;
    if (stream < 0) stream = 0;
    max_size = (size_t)size;
    uint8_t *buf = (uint8_t *)malloc(max_size ? max_size : 1);
    if (!buf) return 1;
    fill_data(buf, max_size, 0x9e3779b9u);
    printf("%llu\n", (unsigned long long)run_ops(buf, (size_t)size, stream, ops));
    free(buf);
    return 0;
  }
  uint8_t *buf = (uint8_t *)malloc(max_size ? max_size : 1);
  if (!buf) return 1;
  fill_data(buf, max_size, 0x9e3779b9u);
  if (size >= 0) {
    if (stream < 0) {
      bench_row(buf, (size_t)size, 0);
      bench_row(buf, (size_t)size, 1);
    } else {
      bench_row(buf, (size_t)size, stream);
    }
    free(buf);
    return 0;
  }
  for (size_t i = 0; i < sizeof(sizes) / sizeof(sizes[0]); i++) {
    if (stream != 1) bench_row(buf, sizes[i], 0);
    if (stream != 0) bench_row(buf, sizes[i], 1);
  }
  (void)sink;
  free(buf);
  return 0;
}
