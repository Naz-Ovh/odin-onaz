# secp256k1

Odin binding over Bitcoin Core's libsecp256k1 v0.8.0 (secp256k1 ECDSA over
the Bitcoin curve): secret/public key handling, BIP-32 tweak addition,
RFC 6979 deterministic ECDSA signing with strict low-S verification,
recoverable signatures for Ethereum-style public key recovery, and ECDH.
The recovery (`ENABLE_MODULE_RECOVERY=1`) and ECDH (`ENABLE_MODULE_ECDH=1`)
modules are compiled in; all other upstream modules (Schnorr, MuSig, ...)
are not. Native Linux/Windows/macOS and `js_wasm32` targets are supported.
Import it from any project with

    import "onaz:crypto/secp256k1"

built with `-collection:onaz=<path to the packages/onaz directory>` — the
collection root is the Onaz checkout. After building the archive, run

    odin test crypto/secp256k1 -collection:onaz=.

## Building the C archive

The archive (`lib/libonaz_secp256k1.a` on POSIX, `lib/libonaz_secp256k1.lib`
on Windows) and the wasm32 relocatable object
(`lib/libonaz_secp256k1.wasm.o` for `js_wasm32`) next to the Odin sources
are generated, not shipped, so build the one you need once per copy (and
after changing the libsecp256k1 source, `c/shim.c` or `c/wasm_runtime.c`).

`just native-libs secp256k1`, run from the Onaz root, fetches the pinned
source into `lib/crypto/secp256k1/vendor/` when you have none, then runs the
native build script below (`just native-libs` does the same for every native
archive). It does not build the wasm object. The scripts themselves never
download.

### Linux and macOS (build_lib.sh)

    sh crypto/secp256k1/build_lib.sh

The script needs only a POSIX shell, a C compiler (`cc`, override with a
single program path in `CC`), `ar` and optionally `ranlib`. It never
downloads anything and adds no dependencies. It compiles the pinned
libsecp256k1 v0.8.0 sources (`src/secp256k1.c`, `src/precomputed_ecmult.c`,
`src/precomputed_ecmult_gen.c`) plus `c/shim.c` at `-O2` with C11,
`-fPIC` and `_GNU_SOURCE`. Precomputed-table defines follow the upstream
CMake defaults (see the top-level `CMakeLists.txt` in the vendored tree):
`ECMULT_WINDOW_SIZE=15` and `COMB_BLOCKS=43`, `COMB_TEETH=6` (the 86 KiB
signing table, `SECP256K1_ECMULT_GEN_KB=86`). These are the only
configurations that work with the shipped tables: `precomputed_ecmult_gen.c`
carries tables only for `(COMB_BLOCKS, COMB_TEETH)` = (2, 5), (11, 6) and
(43, 6), and `precomputed_ecmult.c` errors out above
`ECMULT_WINDOW_SIZE=15`. `SECP256K1_NO_API_VISIBILITY_ATTRIBUTES` keeps the
exported symbols plain for a static archive on every OS. The shim alone is
compiled with `-Wall -Wextra` and must stay warning-free; upstream
`secp256k1.c` is not (its internal `static` helpers warn as unused under
`-Wextra` when the other modules are disabled), so those flags are not
applied to it.

#### Unused code is left out (Linux)

The archive is built with `-ffunction-sections -fdata-sections`, and
`ffi_linux.odin` passes `--gc-sections` to the linker. An app therefore gets
only the C functions and tables it reaches, with no extra build flag. The
linker flag applies to the whole app link. Size added to a stripped app:

| App uses | Before | Now |
|---|---|---|
| sign | 1,294 KB | 140 KB |
| sign and verify | 1,295 KB | 1,271 KB |

Verification and recovery keep the 1 MiB `ECMULT_WINDOW_SIZE=15` table,
because they use it. This is not set up or measured on Windows and macOS.

### WebAssembly / js_wasm32 (build_lib.sh wasm)

    sh crypto/secp256k1/build_lib.sh wasm
    # or, from the Onaz root:
    just secp256k1-wasm-lib

This builds `lib/libonaz_secp256k1.wasm.o`, a relocatable `wasm32` object
that `ffi_js.odin` links into Odin `-target:js_wasm32` builds through
`foreign import secp {"lib/libonaz_secp256k1.wasm.o"}`. It compiles the same
three upstream sources and `c/shim.c` plus `c/wasm_runtime.c` with
`clang --target=wasm32-unknown-unknown -O2 -ffreestanding -nostdlib` (same
module and precomputed-table defines as native), then combines them with
`wasm-ld -r`. Wasm mode needs clang with the `wasm32` target, `wasm-ld`, a
POSIX shell, and the header-only `vendor/libc-shim/include` directory from
the installed Odin tree (found through `ODIN_ROOT` or `odin root`). Override
the tools with `WASM_CC` and `WASM_LD`. `-std=gnu11` is used because Odin's
libc-shim `stdlib.h` uses `typeof`; `-DUSE_EXTERNAL_DEFAULT_CALLBACKS=1` lets
`c/wasm_runtime.c` supply the default callbacks without pulling in stdio.
`build_lib.ps1` has no wasm mode; run `build_lib.sh wasm` from a POSIX shell
(for example WSL or Git Bash on Windows).

`c/wasm_runtime.c` supplies `malloc`/`free` from a 128 KiB static heap with
a coalescing first-fit free list, `memcmp`, and the two default callbacks
(trapping, matching upstream's abort). Odin's js runtime already provides
`memcpy`, `memset`, `memmove` and `__multi3`, so the wasm object does not
define those. `core:crypto.rand_bytes` on `js_wasm32` reaches
`crypto.getRandomValues` through Odin's `odin_env.rand_bytes` import
(`base/runtime/os_specific_js.odin`, `core/sys/wasm/js/odin.js`), so context
randomization works in the browser and under Node with `odin.js`.

### Pointing at the libsecp256k1 source

Set `ONAZ_SECP256K1_DIR` to an existing libsecp256k1 v0.8.0 directory
containing `src/secp256k1.c` (for example a checkout of the pinned commit
below, or a host app's fetched copy). `SECP256K1_DIR` is accepted as a
fallback when the first variable is unset or empty. A relative path
resolves against the working directory the script is run from:

    ONAZ_SECP256K1_DIR="/path with spaces/secp256k1-0.8.0" sh crypto/secp256k1/build_lib.sh

When neither variable is set, the script looks inside this package:

    crypto/secp256k1/vendor/secp256k1-0.8.0/

Drop a pinned v0.8.0 tree there (`crypto/secp256k1/vendor/` is
git-ignored) for a standalone Onaz checkout. If it is missing too, the
script stops with an error naming both options. Other libsecp256k1
versions are not validated beyond the required files being present; the
shim targets the v0.8.0 API.

### Freshness and switching sources

A successful build writes the canonical source path to
`lib/.libonaz_secp256k1.source` (native) or
`lib/.libonaz_secp256k1.wasm.source` (wasm) next to the artifact. A later
run reuses the artifact only when that stamp matches the selected source
directory and no source (`src/secp256k1.c`, the two precomputed tables, the
three public headers), the shim, `c/wasm_runtime.c` (wasm mode) or the
script is newer than the artifact. Pointing `ONAZ_SECP256K1_DIR` at a
different tree therefore always rebuilds, even when the new sources carry
older timestamps than the artifact.

### Windows (build_lib.ps1)

    pwsh crypto/secp256k1/build_lib.ps1

The PowerShell counterpart of `build_lib.sh`: same sources, same
defines plus `_CRT_SECURE_NO_WARNINGS`, no `_GNU_SOURCE`. It needs
MSVC Build Tools (`cl` + `lib` on PATH, so open a Developer PowerShell
for VS 2022) or `clang-cl` + `llvm-lib` as fallback, and compiles with
`/O2 /MD /std:c11` to match Odin's default CRT. Source selection and the
freshness rule mirror `build_lib.sh` exactly (`ONAZ_SECP256K1_DIR`,
fallback `SECP256K1_DIR`, then `crypto\secp256k1\vendor\secp256k1-0.8.0`).
It never downloads anything.

### macOS

`build_lib.sh` on macOS builds the darwin archive with clang (`cc`); no
change needed. `ffi_darwin.odin` links `lib/libonaz_secp256k1.a`. Build
on the target Mac (do not reuse a Linux `.a`), then `odin test` as
above. Cross-checks from Linux are listed under "Tests" below.

## Platform support

- **Linux:** fully supported; `SECP256K1_SUPPORTED` is true
  (`ffi_linux.odin`).
- **Windows:** supported after `build_lib.ps1`; `SECP256K1_SUPPORTED`
  is true (`ffi_windows.odin` links `lib/libonaz_secp256k1.lib`). Until
  the script is run on Windows, `-target:windows_amd64` still
  type-checks against the binding.
- **macOS:** supported after `build_lib.sh` on the Mac;
  `SECP256K1_SUPPORTED` is true (`ffi_darwin.odin`). Cross-checks run
  anywhere.
- **WebAssembly (`js_wasm32`):** supported after `build_lib.sh wasm`;
  `SECP256K1_SUPPORTED` is true (`ffi_js.odin` links
  `lib/libonaz_secp256k1.wasm.o`). The Odin side must provide its
  `odin_env` imports (`write`, `rand_bytes`); Odin's
  `core/sys/wasm/js/odin.js` runtime does.
- Targets with none of those bindings use `ffi_stub.odin`:
  `SECP256K1_SUPPORTED` is false and `context_create` returns
  `Error.Unsupported_Platform` without touching C. Never reuse one target's
  archive or object on another.

## C shim (c/shim.c)

libsecp256k1's opaque structs (`secp256k1_context`, `secp256k1_pubkey`,
the signature types) and its default abort-on-illegal-input callbacks
never reach Odin. `c/shim.c` exposes flat byte-buffer functions only
(declared by hand in the `ffi_*.odin` files), installs silent no-op
illegal/error callbacks on every context it creates, validates all
pointers and lengths before calling upstream, and returns 1/0 instead of
aborting. Secret keys are copied to a stack buffer inside the shim, used,
and scrubbed with a volatile loop; failing tweak operations never write
partial results to the caller's buffer. On `js_wasm32`, `c/wasm_runtime.c`
also supplies the tiny freestanding runtime described above.

## API

See `secp256k1.odin`. Types: `Error`, `Context` (zero value invalid and
safe: `context_destroy` is idempotent, every other operation reports
`.Context_Invalid` or `false`), `Secret_Key`, `Public_Key_Compressed`,
`Public_Key_Uncompressed`, `Public_Key_XY` (raw X||Y, no `0x04` prefix),
`Signature` (compact r||s, low-S), `Recoverable_Signature` (r, s,
`recovery_id` 0..=3).

- Lifecycle: `context_create` (randomized by default from
  `core:crypto.rand_bytes`), `context_destroy`, `context_randomize`.
- Keys: `secret_key_verify`, `secret_key_generate`,
  `secret_key_zero`, `public_key_create_compressed` /
  `_uncompressed` / `_xy`, `public_key_compress` / `_decompress`
  (accept 33- or 65-byte inputs), `public_key_verify`.
- BIP-32 tweaks: `secret_key_tweak_add`, `public_key_tweak_add`
  (a zero tweak is the identity, per upstream; a tweak that zeroes the
  result or is >= the curve order is `.Invalid_Tweak`).
- ECDSA: `sign` (RFC 6979 deterministic, low-S), `verify` (strict:
  high-S signatures are rejected), `sign_recoverable`,
  `recover_compressed` / `recover_uncompressed` / `recover_xy`
  (`recovery_id >= 4` is `.Invalid_Recovery_Id`; a high-S signature is
  `.High_S` — the explicit `recover_*_allow_high_s` forms accept one
  for callers that handle malleability themselves). `Secret_Key` is
  passed by value, so callee frames hold copies of the caller's key
  that are wiped internally where practical, plus stack reuse.
- ECDH: `ecdh` (upstream default SHA-256 hash of the compressed point).

All fallible procedures are marked `@(require_results)` and return a
typed `Error`; there is no hidden allocation (the context itself is
allocated by C `malloc` inside `secp256k1_context_create` and released
by `context_destroy`).

## Tests

`secp256k1_test.odin` covers: the generator point for private key 1
(compressed, uncompressed and XY forms) and Foundry/Anvil account #0
(uncompressed public key plus `keccak256(xy)[12:]` address, computed
with `core:crypto/legacy/keccak` in the test); secret-key boundaries
(0, N and N+1 rejected, 1 and N-1 accepted); key generation and zeroing;
compress/decompress round-trips and bad lengths; RFC 6979 repeatability
and `verify` true/false cases (flipped message bit, flipped signature
bit, wrong public key, high-S rejected); recoverable-sign round-trips in
all three encodings, invalid recovery ids and wrong-message recovery;
BIP-32 tweak commutativity plus zero-result and >= N tweak rejection;
ECDH commutativity in both encodings; and zero-`Context{}` safety
(destroying it, and every operation on it, never crashes).

Run from the Onaz root:

    odin test crypto/secp256k1 -collection:onaz=. -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true

`secp256k1_test.odin` carries `#+build !js` because `core:testing` does not
compile for `js_wasm32`; the wasm binding is exercised by `example_wasm/`
instead. It signs, verifies and recovers the Foundry/Anvil account #0 key
vector above, printing deterministic results on native and `js_wasm32`:

    odin build crypto/secp256k1/example_wasm -collection:onaz=. -target:js_wasm32 -out:/tmp/example_wasm.wasm
    node crypto/secp256k1/example_wasm/run_node.cjs /tmp/example_wasm.wasm
    odin run crypto/secp256k1/example_wasm -collection:onaz=.

`run_node.cjs` loads Odin's `core/sys/wasm/js/odin.js` runtime with a small
file-based `fetch` shim; the wasm and native outputs are identical.

Cross-checks that need no Windows/macOS archive on a Linux host
(`odin check` type-checks the foreign bindings without linking):

    odin check crypto/secp256k1 -collection:onaz=. -no-entry-point -target:windows_amd64
    odin check crypto/secp256k1 -collection:onaz=. -no-entry-point -target:darwin_arm64
    odin check crypto/secp256k1 -collection:onaz=. -no-entry-point -target:js_wasm32

## Upstream

Pinned: libsecp256k1 v0.8.0, commit
`6e2c8bc4ecdc6e71dbe7a368f360d8d453ce435d` (Bitcoin Core). Distributed
under the MIT license; see `COPYING` in the vendored tree
(`vendor/secp256k1-0.8.0/COPYING`). The vendored tree is git-ignored and
never modified by the build scripts — `c/shim.c` and `c/wasm_runtime.c` are
the only local C code. Cross-check a rebuilt archive against upstream by building the
same commit with CMake (`-DSECP256K1_ENABLE_MODULE_RECOVERY=ON
-DSECP256K1_ENABLE_MODULE_ECDH=ON`, default `SECP256K1_ECMULT_GEN_KB=86`
and `SECP256K1_ECMULT_WINDOW_SIZE=15`) and comparing the public-key
vectors in the tests above.
