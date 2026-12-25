# tools/bench_blake3

Benchmark for `onaz:crypto/blake3` and `core:crypto/sha2` (SHA-256), plus a
reference harness for the official BLAKE3 C implementation. Sizes are 0, 64,
1024, 8 KiB, 64 KiB, 1 MiB and 16 MiB; each runs one-shot and streamed in
64 KiB pieces. All output is under the git-ignored `build/bench_blake3/`.

## Build and run

```sh
mkdir -p build/bench_blake3
# Odin package and SHA-256
odin build tools/bench_blake3 -collection:onaz=lib -o:speed \
	-out:build/bench_blake3/bench_blake3
./build/bench_blake3/bench_blake3
./build/bench_blake3/bench_blake3 --impl blake3 --size 1024 --mode oneshot
./build/bench_blake3/bench_blake3 --impl blake3 --size 64 --mode oneshot --ops 20
```

`--ops N` runs exactly N operations and prints the digest accumulator, for
exact instruction counts with `/tmp/opencode/evm-run/step`; run N and 2N and
take the difference to cancel process startup.

## Official reference

The official source is BLAKE3 1.8.9, pinned by SHA-256:

- Tarball `https://github.com/BLAKE3-team/BLAKE3/archive/refs/tags/1.8.9.tar.gz`
  SHA-256 `e5c4e4cc0cf38530aa34ed9db3579e0bcfb8a130029f724196a7e8ec9be69748`
- `c/blake3.c` SHA-256
  `b118ddf7cf9e6e5ef3fded72dcb1acf9dfdc4ea923cbe4605900ad6ee9afe1af`
- `c/blake3_avx2.c` SHA-256
  `8b3516a8e42d981a9868ef670b1698f6d10207283086bd810b11cdaac1aca8f1`
- `c/blake3_avx2_x86-64_unix.S` SHA-256
  `9ffcf1471d9024368e994a724b84ea0e02ada58bbc17367801ef77e4f5e47ead`
- `test_vectors/test_vectors.json` SHA-256
  `dcb91ea8accc77e6d6e632af7cdc1a99a9f3ae78cf648da595c7d064db32f624`

Downloaded sources, object files and reference binaries stay in
`build/bench_blake3/` and are never imported or referenced by `lib/`.

```sh
cd build/bench_blake3
curl -sSL -o blake3-1.8.9.tar.gz \
	https://github.com/BLAKE3-team/BLAKE3/archive/refs/tags/1.8.9.tar.gz
sha256sum blake3-1.8.9.tar.gz
tar xzf blake3-1.8.9.tar.gz BLAKE3-1.8.9/c BLAKE3-1.8.9/test_vectors
SRC=BLAKE3-1.8.9/c HARNESS=../../tools/bench_blake3/c_ref.c
mkdir -p obj
gcc -O3 -std=c11 -c $SRC/blake3.c -I$SRC -o obj/blake3.o
gcc -O3 -std=c11 -c $SRC/blake3_dispatch.c -I$SRC -DBLAKE3_NO_AVX512 -o obj/dispatch_asm.o
gcc -O3 -std=c11 -c $SRC/blake3_portable.c -I$SRC -o obj/portable.o
gcc -O3 -c $SRC/blake3_sse2_x86-64_unix.S -o obj/sse2_asm.o
gcc -O3 -c $SRC/blake3_sse41_x86-64_unix.S -o obj/sse41_asm.o
gcc -O3 -c $SRC/blake3_avx2_x86-64_unix.S -o obj/avx2_asm.o
gcc -O3 -std=c11 -I$SRC -DREF_LABEL='"blake3_c_avx2"' $HARNESS \
	obj/blake3.o obj/dispatch_asm.o obj/portable.o obj/sse2_asm.o \
	obj/sse41_asm.o obj/avx2_asm.o -o ref_c_avx2
gcc -O3 -std=c11 -c $SRC/blake3_dispatch.c -I$SRC -DBLAKE3_NO_SSE2 \
	-DBLAKE3_NO_SSE41 -DBLAKE3_NO_AVX2 -DBLAKE3_NO_AVX512 -o obj/dispatch_port.o
gcc -O3 -std=c11 -I$SRC -DREF_LABEL='"blake3_c_port"' $HARNESS \
	obj/blake3.o obj/dispatch_port.o obj/portable.o -o ref_c_port
./ref_c_avx2
./ref_c_port
```

For the C intrinsics build, compile `blake3_sse2.c` with `-msse2`,
`blake3_sse41.c` with `-msse4.1`, `blake3_avx2.c` with `-mavx2`, and link
them with `blake3.c`, `blake3_portable.c`, and a `blake3_dispatch.c` built
with `-DBLAKE3_NO_AVX512` (label `blake3_c_intr`).
