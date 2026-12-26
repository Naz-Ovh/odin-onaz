# bench_compare

One command runs the same EVM operations in Odin-Onaz, Alloy (Rust) and Ox
(JavaScript) on one machine and prints time, CPU time, allocations, peak
bytes, and the rows where Odin loses. Every implementation is checked to
produce identical result bytes before any timing starts; a mismatch stops the
run.

## Run

From the repository root:

```sh
node tools/bench_compare/run.cjs --onaz=lib
```

To test the current committed library source instead of the working tree:

```sh
node tools/bench_compare/run.cjs --prepare-base --onaz=build/compare/base/lib
```

Options:

- `--onaz=<dir>` (required): library directory passed to Odin as
  `-collection:onaz=<dir>`.
- `--rounds=N` (default 9, minimum 9): interleaved rounds; the table prints
  the median and minimum.
- `--prepare-base`: extract `git archive HEAD` into `build/compare/base` and
  copy the generated, git-ignored libsecp256k1 archive/wasm object from the
  working tree so the base build links the same pinned v0.8.0 object.
- `--skip-build`: reuse binaries already under `build/compare/`.

The driver builds all native, `js_wasm32`, Rust and JS parts, runs the
verification pass, then interleaved pinned runs with nine or more rounds. It
prints CPU model, versions, crypto backends, load average and a warning when
load is over 1. Results are written to `build/compare/results.json`.
The driver does not add any `just` recipe.

## Layout

- `fixtures.txt`: the one shared fixture file. Its format is
  `== section-name` followed by one line (or a list of lines) of raw fixture
  data. RPC sections contain the exact JSON bytes decoded by all three
  implementations: `rpc_logs_1_response`, `rpc_logs_1000_response`,
  `rpc_logs_4000_response`, `rpc_receipt_response`, `rpc_block_response`.
  Typed-data sections are raw JSON. Odin embeds the same file at compile time
  through `#load("../fixtures.txt")`; Rust includes it through `include_str!`;
  Node reads it at runtime. No fixture is re-serialized by any language.
- `odin/`: Odin benchmark program (`main.odin`, fixture parser, row modules,
  `minimal/main.odin` minimal sign-and-encode-transfer program).
- `alloy/`: `Cargo.toml`, `Cargo.lock`, `src/` benchmark, and
  `src/bin/minimal.rs`.
- `ox/`: `package.json`, `package-lock.json`, `bench/` (`run.mjs` combined
  Node process, row modules, `minimal.mjs`).
- `run.cjs`: the driver.

Downloads and build output live only in `build/compare/` (git-ignored, on
disk; `TMPDIR` also points there). Pinned versions: `alloy = "=2.9.1"` in
`Cargo.toml`/`Cargo.lock`, `ox = "1.10.7"` in `package.json`/`package-lock.json`.
`npm ci --ignore-scripts` installs Ox and its own dependencies. Cargo and npm
run with isolated `HOME`/cache/config, a neutral user agent, and no registry
tokens. Nothing under `lib/` refers to Alloy or Ox.

## Rows

| Row id | Operation | Notes |
| --- | --- | --- |
| `keccak_32`, `keccak_68`, `keccak_4096` | Keccak-256 of 32, 68, 4096 bytes | mutated last byte per iteration |
| `address_parse_lower` | validate/parse 8 lowercase addresses | 33,000 unique pool inputs |
| `address_parse_checksum` | validate/parse checksummed addresses | 33,000 unique pool inputs |
| `address_checksum_write` | write EIP-55 checksummed address | Odin `_buf` and Alloy `to_checksum_raw` are stack writes; Ox returns a string |
| `u256_dec_read` | decimal U256 parse | |
| `u256_hex_read` | QUANTITY hex U256 parse | Odin enforces canonical QUANTITY; fixtures are canonical |
| `u256_dec_write` | decimal U256 format | |
| `u256_hex_write` | QUANTITY hex U256 format | |
| `erc20_encode_static` | ERC-20 `transfer(address,uint256)` calldata encode, static types | Odin prebuilt `Abi_Type`, Alloy `sol!`, Ox prebuilt `AbiFunction` |
| `erc20_encode_generated` | same encode with build-time generated code | Odin `tools/abigen` `transfer_encode`; Alloy/Ox run the same static code |
| `erc20_encode_dynamic` | same encode, runtime ABI | Odin `parse_type` + `encode_call`, Alloy runtime dyn-abi/`Function::parse`, Ox `AbiFunction.from` per call |
| `erc20_decode_static` | static calldata decode | |
| `erc20_decode_direct` | same decode for one known function | Odin: written by hand with the strict `abi.Word_Reader`; Alloy/Ox run the same static code |
| `erc20_decode_dynamic` | runtime ABI calldata decode | |
| `tuple_array_encode` | `(address,uint256,bytes)[]` encode | runtime type parsed per call in each |
| `tuple_array_decode` | `(address,uint256,bytes)[]` decode | |
| `tx1559_encode` | signed EIP-1559 transaction encode | Odin validates fields; Ox `serialize` calls `assert`; Alloy `encoded_2718` does not validate |
| `tx1559_decode` | signed EIP-1559 decode (then re-encode) | Ox input is a hex string and decodes hex internally; Odin/Alloy take raw bytes |
| `tx1559_hash` | signed EIP-1559 transaction hash | hash of encoded signed tx, recomputed every iteration |
| `tx7702_encode` | signed EIP-7702 encode with authorization list | |
| `eip712_permit_hash` | EIP-712 Permit signing hash | typed data schema is runtime JSON, parsed once outside timing |
| `eip712_mail_hash` | EIP-712 Mail signing hash | standard Ether Mail vector; parsing outside timing |
| `secp256k1_sign` | RFC6979 recoverable sign of a 32-byte hash | Odin libsecp256k1; Rust k256 / secp256k1 crate; Ox noble |
| `secp256k1_recover` | recover address from signature | |
| `rpc_logs_1`, `rpc_logs_1000`, `rpc_logs_4000` | decode full `eth_getLogs` JSON-RPC reply | see differences below |
| `rpc_receipt` | decode one JSON-RPC transaction receipt reply | |
| `rpc_block` | decode one JSON-RPC block reply (hash transactions) | |
| `rpc_get_balance_request` | build an `eth_getBalance` request | JSON strings are canonicalized (sorted keys) before comparing checksums |
| `userop_v08_hash` | ERC-4337 v0.8 userOp hash | Ox has it; Alloy is `n/a` (not emulated) |

`erc20_encode_static` and `erc20_decode_static` measure our general API, which
works with types at run time. `erc20_encode_generated` uses code that
`tools/abigen` wrote for one contract (`odin/erc20_gen.odin`, the command is in
its header), like Alloy's `sol!`. `abigen` has no decoder for call inputs yet, so
`erc20_decode_direct` is written by hand with the reader that generated code
uses. Alloy and Ox run the same code in both kinds of rows.

All offered rows are verified equal across implementations before timing.
Canonical checksum streams are FNV-1a/64 over fields in a fixed order; text
outputs are fed as exact bytes, binary outputs as raw bytes, and numeric
results big-endian. The fixed expected values in `fixtures.txt` (transaction
raw bytes/hashes, calldata, nested encoding, EIP-712 hashes, signature) are
also asserted by each implementation during verification.

## Entropy and fairness

- Release builds: Odin `-o:speed -lto:thin -min-link-libs`; Rust release with
  `opt-level = 3`, `lto = "thin"`, `codegen-units = 1`, default panic (`unwind`);
  Ox under Node v26 with warmup and `--expose-gc`.
- Baseline CPU: Odin default x86-64 target and Rust default x86-64 target.
  Native-CPU builds are a separate table/column: Odin `-microarch:native` and
  Rust `RUSTFLAGS="-C target-cpu=native"` (default Alloy features).
- Alloy columns: `alloy-default` (Alloy default features plus the needed
  `dyn-abi`, `eip712`, `consensus`, `eips`, `rpc-types`, `json-rpc`,
  `signer-local`, `k256`, `json` features; crypto backend k256, Keccak
  RustCrypto sha3) and `alloy-fast` (Alloy's default features plus `asm-keccak` and
  `secp256k1` instead of `k256`; crypto backend libsecp256k1 via the
  `secp256k1` crate and `keccak-asm`).
- Odin uses libsecp256k1 v0.8.0 (same C library as the fast Alloy column for
  ECDSA) and `core:crypto/legacy/keccak`. Ox uses `@noble/curves` and
  `@noble/hashes`.
- No constant folding: inputs are opaque runtime data varied per iteration
  (fixture pools, mutated bytes/fields/nonces, 33,000 unique address pool),
  and every output is consumed into a printed sink; Rust also uses
  `std::hint::black_box`.
- JSON and JS: Ox and the Odin `js_wasm32` build run in the same Node process
  (one process per round); Odin WASM is its own column because it is what a
  browser user compares with Ox. Node runs with `--expose-gc`.
- Interleaved rounds: every round rotates the start implementation and runs
  all implementations once, pinned to one CPU with `taskset -c` when allowed.
  The table reports median and minimum over at least 9 rounds. The driver
  prints CPU model, versions and load average and warns if load is over 1.
- Memory: Odin uses `core:mem.Tracking_Allocator` in a separate allocation
  pass; Rust uses a counting global allocator (`counting_alloc.rs`) in a separate pass
  with counting disabled during timing; Ox reports `n/a (JS)` for allocation
  counts and approximates bytes from the `process.memoryUsage().heapUsed`
  difference around one operation (approximate; V8 GC can absorb or defer
  allocations). Peak for Odin/Rust is maximum live bytes during the allocation
  pass; V8 numbers are not comparable to allocator peak bytes.
- Binary size: minimal "sign and encode a transfer" program in each:
  Odin native and `.wasm`, Rust Alloy native, and Ox bundled with
  `bun build --target=node --minify` (no new bundler installed). Native
  binaries are measured after `strip --strip-all`; the wasm size removes
  custom sections (equivalent to `wasm-strip`; GNU `strip` does not handle
  wasm).

## Known differences beside rows

- `userop_v08_hash` is `n/a` in Alloy, as allowed by the brief.
- Ox caches parsed signature hashes, EIP-712 type hashes and address
  checksums. Address rows use 33,000 unique addresses and the driver clears
  Ox's global caches before each timed row so the checksum rows measure a
  cache miss. Dynamic ABI and EIP-712 rows repeat one type/signature, so Ox's
  global type/signature caches hit after the first call; the table notes this
  as the library's actual repeated-call behavior.
- Odin's `decode_result_logs` and `decode_result_block` are private at the
  base revision. Therefore the Odin `rpc_logs_*` and `rpc_block` rows use the
  public `client.get_logs` / `client.get_block_by_number` path with a
  `Custom_Transport` that returns the fixture response. That path includes
  request building, one response copy, JSON-RPC envelope parsing and result
  decoding. `rpc_receipt` uses the public `parse_response` +
  `decode_result_receipt`. Alloy and Ox decode the full JSON-RPC reply from the
  same fixture bytes (`serde_json::Response<T>` and
  `JSON.parse` + `RpcResponse.parse` + typed `fromRpc`).
- Odin `rpc_logs_*` use `core:encoding/json` DOM parsing plus a checked
  validator scan; Rust uses streaming `serde_json`; Ox uses V8 `JSON.parse`
  plus `Log.fromRpc`. This is the largest observed source of allocation and
  time differences.
- `erc20_decode_*` passes `checksumAddress: false` to Ox to match Odin and
  Alloy, which parse raw 20-byte addresses without EIP-55 formatting.
- EIP-712 rows hash runtime typed data parsed once from JSON; Ox's type-hash
  cache is inside the library.
- Odin `rpc_get_balance_request` builds JSON text; Ox builds an `RpcRequest`
  object and serializes it with `JSON.stringify`; all three checksums hash the
  canonical sorted-key JSON so key order is not treated as a difference.

## Verification and checks

The Odin program passes the repository's strict check flags against the base
library:

```sh
FLAGS="-collection:onaz=build/compare/base/lib -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors"
odin check tools/bench_compare/odin $FLAGS
```

`git status` must show no downloaded files: only the tracked/untracked source
files under `tools/bench_compare/`; `build/` is ignored.

## Provisional first table

Run: `node tools/bench_compare/run.cjs --onaz=build/compare/base/lib --rounds=9`
against `git archive HEAD` in `build/compare/base` (library source at HEAD;
the generated libsecp256k1 archive/wasm object was copied from the working
tree because it is git-ignored). Verification matched all 31 rows across
odin, alloy-default, alloy-fast, ox and wasm before timing (`userop_v08_hash`
is n/a in Alloy). Host: Intel Core i3-10100, pinned CPU 0, loadavg
5.49 8.93 11.30 at start, so this table is **provisional** and noisy from
other workers. Full data including the exact median/min values is in
`build/compare/results.json`; the driver printed the same tables below.

### Baseline CPU builds

Baseline CPU builds (median and minimum over 9 interleaved rounds; allocs/bytes per op)
| Row | Impl | Time ns/op median [min] | CPU ns/op median | Allocs/op | Bytes/op | Peak bytes |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| keccak_32 | odin | 1144.5 [862.9] | 1145.0 | 0.00 | 0.0 | 0 |
| keccak_32 | alloy-default | 626.4 [403.5] | 626.7 | 0.00 | 0.0 | 0 |
| keccak_32 | alloy-fast | 527.1 [355.5] | 527.2 | 0.00 | 0.0 | 0 |
| keccak_32 | ox | 2662.9 [2269.8] | 2665.3 | n/a (JS) | n/a (JS) | ~3544 (heapUsed) |
| keccak_32 | wasm | 1668.5 [1417.7] | n/a | 0.00 | 0.0 | 0 |
| keccak_68 | odin | 1032.7 [889.5] | 1033.0 | 0.00 | 0.0 | 0 |
| keccak_68 | alloy-default | 607.3 [404.5] | 607.4 | 0.00 | 0.0 | 0 |
| keccak_68 | alloy-fast | 520.5 [363.2] | 520.6 | 0.00 | 0.0 | 0 |
| keccak_68 | ox | 2126.7 [1762.6] | 2128.3 | n/a (JS) | n/a (JS) | ~4048 (heapUsed) |
| keccak_68 | wasm | 2199.8 [1675.6] | n/a | 0.00 | 0.0 | 0 |
| keccak_4096 | odin | 32477.3 [28558.0] | 32490.3 | 0.00 | 0.0 | 0 |
| keccak_4096 | alloy-default | 15311.5 [10846.1] | 15314.3 | 0.00 | 0.0 | 0 |
| keccak_4096 | alloy-fast | 14425.3 [10278.9] | 14428.8 | 0.00 | 0.0 | 0 |
| keccak_4096 | ox | 81031.6 [60278.0] | 81100.0 | n/a (JS) | n/a (JS) | ~7352 (heapUsed) |
| keccak_4096 | wasm | 67070.0 [46403.9] | n/a | 0.00 | 0.0 | 0 |
| address_parse_lower | odin | 136.4 [109.2] | 136.4 | 0.00 | 0.0 | 0 |
| address_parse_lower | alloy-default | 23.1 [16.4] | 23.1 | 0.00 | 0.0 | 0 |
| address_parse_lower | alloy-fast | 22.2 [16.2] | 22.3 | 0.00 | 0.0 | 0 |
| address_parse_lower | ox | 406.7 [330.7] | 406.9 | n/a (JS) | n/a (JS) | ~3856 (heapUsed) |
| address_parse_lower | wasm | 148.9 [109.3] | n/a | 0.00 | 0.0 | 0 |
| address_parse_checksum | odin | 1618.5 [1354.6] | 1619.0 | 0.00 | 0.0 | 0 |
| address_parse_checksum | alloy-default | 682.2 [449.4] | 682.5 | 0.00 | 0.0 | 0 |
| address_parse_checksum | alloy-fast | 484.4 [426.0] | 484.6 | 0.00 | 0.0 | 0 |
| address_parse_checksum | ox | 8605.8 [6196.6] | 8613.4 | n/a (JS) | n/a (JS) | ~5248 (heapUsed) |
| address_parse_checksum | wasm | 2250.8 [1724.6] | n/a | 0.00 | 0.0 | 0 |
| address_checksum_write | odin | 1265.8 [1182.6] | 1266.1 | 0.00 | 0.0 | 0 |
| address_checksum_write | alloy-default | 690.4 [423.9] | 690.7 | 0.00 | 0.0 | 0 |
| address_checksum_write | alloy-fast | 561.8 [399.4] | 562.1 | 0.00 | 0.0 | 0 |
| address_checksum_write | ox | 4620.1 [3813.7] | 4626.0 | n/a (JS) | n/a (JS) | ~3872 (heapUsed) |
| address_checksum_write | wasm | 2089.4 [1556.9] | n/a | 0.00 | 0.0 | 0 |
| u256_dec_read | odin | 99.4 [76.8] | 99.4 | 0.00 | 0.0 | 0 |
| u256_dec_read | alloy-default | 75.5 [47.8] | 75.5 | 0.00 | 0.0 | 0 |
| u256_dec_read | alloy-fast | 66.9 [46.8] | 66.9 | 0.00 | 0.0 | 0 |
| u256_dec_read | ox | 270.4 [257.9] | 270.8 | n/a (JS) | n/a (JS) | ~304 (heapUsed) |
| u256_dec_read | wasm | 842.1 [632.1] | n/a | 0.00 | 0.0 | 0 |
| u256_hex_read | odin | 25.9 [17.7] | 25.9 | 0.00 | 0.0 | 0 |
| u256_hex_read | alloy-default | 38.1 [25.4] | 38.1 | 0.00 | 0.0 | 0 |
| u256_hex_read | alloy-fast | 36.5 [24.6] | 36.5 | 0.00 | 0.0 | 0 |
| u256_hex_read | ox | 318.7 [205.7] | 319.0 | n/a (JS) | n/a (JS) | ~360 (heapUsed) |
| u256_hex_read | wasm | 60.5 [57.3] | n/a | 0.00 | 0.0 | 0 |
| u256_dec_write | odin | 208.7 [167.3] | 208.8 | 0.00 | 0.0 | 0 |
| u256_dec_write | alloy-default | 126.5 [77.3] | 126.5 | 1.00 | 28.0 | 78 |
| u256_dec_write | alloy-fast | 130.4 [73.8] | 130.3 | 1.00 | 28.0 | 78 |
| u256_dec_write | ox | 393.7 [240.8] | 394.4 | n/a (JS) | n/a (JS) | ~256 (heapUsed) |
| u256_dec_write | wasm | 485.5 [358.4] | n/a | 0.00 | 0.0 | 0 |
| u256_hex_write | odin | 161.9 [126.1] | 162.0 | 0.00 | 0.0 | 0 |
| u256_hex_write | alloy-default | 113.6 [62.2] | 113.7 | 1.61 | 18.6 | 66 |
| u256_hex_write | alloy-fast | 107.6 [63.1] | 107.6 | 1.61 | 18.6 | 66 |
| u256_hex_write | ox | 476.7 [388.2] | 477.3 | n/a (JS) | n/a (JS) | ~336 (heapUsed) |
| u256_hex_write | wasm | 102.9 [72.1] | n/a | 0.00 | 0.0 | 0 |
| erc20_encode_static | odin | 236.0 [222.2] | 236.1 | 1.00 | 68.0 | 68 |
| erc20_encode_static | alloy-default | 85.4 [75.2] | 85.5 | 1.00 | 68.0 | 68 |
| erc20_encode_static | alloy-fast | 83.4 [73.5] | 83.5 | 1.00 | 68.0 | 68 |
| erc20_encode_static | ox | 3207.2 [2700.5] | 3207.8 | n/a (JS) | n/a (JS) | ~1024 (heapUsed) |
| erc20_encode_static | wasm | 1170.7 [853.2] | n/a | 1.00 | 68.0 | 68 |
| erc20_encode_dynamic | odin | 1467.3 [1174.6] | 1467.5 | 1.00 | 68.0 | 68 |
| erc20_encode_dynamic | alloy-default | 1683.8 [1022.3] | 1684.1 | 11.00 | 1228.0 | 830 |
| erc20_encode_dynamic | alloy-fast | 1677.8 [990.9] | 1678.1 | 11.00 | 1228.0 | 830 |
| erc20_encode_dynamic | ox | 12499.9 [8886.3] | 12500.6 | n/a (JS) | n/a (JS) | ~6432 (heapUsed) |
| erc20_encode_dynamic | wasm | 4264.1 [3443.4] | n/a | 1.00 | 68.0 | 68 |
| erc20_decode_static | odin | 233.4 [167.4] | 233.5 | 1.00 | 96.0 | 96 |
| erc20_decode_static | alloy-default | 13.6 [11.9] | 13.7 | 0.00 | 0.0 | 0 |
| erc20_decode_static | alloy-fast | 13.9 [11.9] | 13.9 | 0.00 | 0.0 | 0 |
| erc20_decode_static | ox | 6807.5 [4685.5] | 6807.1 | n/a (JS) | n/a (JS) | ~6976 (heapUsed) |
| erc20_decode_static | wasm | 1043.2 [735.1] | n/a | 1.00 | 96.0 | 96 |
| erc20_decode_dynamic | odin | 1245.7 [1117.0] | 1245.9 | 1.00 | 96.0 | 96 |
| erc20_decode_dynamic | alloy-default | 1417.7 [992.7] | 1396.7 | 10.00 | 1240.0 | 830 |
| erc20_decode_dynamic | alloy-fast | 1475.7 [974.8] | 1476.0 | 10.00 | 1240.0 | 830 |
| erc20_decode_dynamic | ox | 9827.4 [8183.9] | 9829.8 | n/a (JS) | n/a (JS) | ~10976 (heapUsed) |
| erc20_decode_dynamic | wasm | 2327.1 [1978.0] | n/a | 1.00 | 96.0 | 96 |
| tuple_array_encode | odin | 2313.8 [1855.9] | 2314.3 | 4.00 | 1192.0 | 808 |
| tuple_array_encode | alloy-default | 1576.9 [1281.2] | 1577.4 | 7.00 | 1448.0 | 928 |
| tuple_array_encode | alloy-fast | 1721.3 [1236.9] | 1721.9 | 7.00 | 1448.0 | 928 |
| tuple_array_encode | ox | 21345.4 [13701.9] | 21348.0 | n/a (JS) | n/a (JS) | ~6872 (heapUsed) |
| tuple_array_encode | wasm | 5048.0 [4447.6] | n/a | 4.00 | 916.0 | 724 |
| tuple_array_decode | odin | 2490.6 [1867.1] | 2491.6 | 13.02 | 1468.7 | 977 |
| tuple_array_decode | alloy-default | 1290.3 [808.8] | 1291.2 | 12.00 | 1713.0 | 1193 |
| tuple_array_decode | alloy-fast | 856.6 [790.7] | 857.3 | 12.00 | 1713.0 | 1193 |
| tuple_array_decode | ox | 46041.9 [31024.9] | 46043.5 | n/a (JS) | n/a (JS) | ~15920 (heapUsed) |
| tuple_array_decode | wasm | 4470.5 [3187.9] | n/a | 13.02 | 1048.7 | 821 |
| tx1559_encode | odin | 624.1 [486.1] | 624.4 | 1.00 | 181.0 | 181 |
| tx1559_encode | alloy-default | 405.5 [294.6] | 405.8 | 1.00 | 181.0 | 181 |
| tx1559_encode | alloy-fast | 399.5 [301.7] | 399.7 | 1.00 | 181.0 | 181 |
| tx1559_encode | ox | 10566.3 [8404.0] | 10565.0 | n/a (JS) | n/a (JS) | ~4808 (heapUsed) |
| tx1559_encode | wasm | 4084.4 [3310.2] | n/a | 1.00 | 181.0 | 181 |
| tx1559_decode | odin | 1666.9 [1028.6] | 1667.5 | 2.00 | 249.0 | 249 |
| tx1559_decode | alloy-default | 473.1 [436.1] | 473.4 | 2.00 | 249.0 | 249 |
| tx1559_decode | alloy-fast | 592.4 [430.8] | 593.3 | 2.00 | 249.0 | 249 |
| tx1559_decode | ox | 30630.3 [21783.8] | 30636.0 | n/a (JS) | n/a (JS) | ~22456 (heapUsed) |
| tx1559_decode | wasm | 7872.0 [5230.7] | n/a | 2.00 | 249.0 | 249 |
| tx1559_hash | odin | 2878.1 [2145.7] | 2879.1 | 1.00 | 181.0 | 181 |
| tx1559_hash | alloy-default | 1131.0 [847.0] | 1131.5 | 1.00 | 181.0 | 181 |
| tx1559_hash | alloy-fast | 1186.5 [805.0] | 1186.9 | 1.00 | 181.0 | 181 |
| tx1559_hash | ox | 27152.8 [19793.6] | 27156.0 | n/a (JS) | n/a (JS) | ~9360 (heapUsed) |
| tx1559_hash | wasm | 6302.5 [4540.4] | n/a | 1.00 | 181.0 | 181 |
| tx7702_encode | odin | 783.5 [710.4] | 784.1 | 1.00 | 211.0 | 211 |
| tx7702_encode | alloy-default | 599.7 [421.5] | 600.3 | 1.00 | 211.0 | 211 |
| tx7702_encode | alloy-fast | 608.5 [406.2] | 609.3 | 1.00 | 211.0 | 211 |
| tx7702_encode | ox | 15399.9 [12742.5] | 15405.0 | n/a (JS) | n/a (JS) | ~6840 (heapUsed) |
| tx7702_encode | wasm | 2272.4 [1880.9] | n/a | 1.00 | 211.0 | 211 |
| eip712_permit_hash | odin | 11157.5 [9528.2] | 11163.2 | 12.00 | 1004.0 | 248 |
| eip712_permit_hash | alloy-default | 7815.9 [4938.2] | 7817.7 | 32.00 | 3532.0 | 1496 |
| eip712_permit_hash | alloy-fast | 7615.7 [4619.7] | 7617.3 | 32.00 | 3532.0 | 1496 |
| eip712_permit_hash | ox | 79420.5 [61097.1] | 79432.0 | n/a (JS) | n/a (JS) | ~25816 (heapUsed) |
| eip712_permit_hash | wasm | 30771.2 [24068.1] | n/a | 12.00 | 876.0 | 192 |
| eip712_mail_hash | odin | 18583.3 [14390.4] | 18587.2 | 18.00 | 1340.0 | 312 |
| eip712_mail_hash | alloy-default | 12841.6 [7833.7] | 12838.5 | 61.00 | 4521.0 | 2213 |
| eip712_mail_hash | alloy-fast | 11147.3 [7333.4] | 11148.7 | 61.00 | 4521.0 | 2213 |
| eip712_mail_hash | ox | 105683 [86240.1] | 105694 | n/a (JS) | n/a (JS) | ~39032 (heapUsed) |
| eip712_mail_hash | wasm | 63918.4 [44983.4] | n/a | 18.00 | 1148.0 | 248 |
| secp256k1_sign | odin | 27993.4 [24668.4] | 28004.4 | 0.00 | 0.0 | 0 |
| secp256k1_sign | alloy-default | 189165 [125114] | 189173 | 0.00 | 0.0 | 0 |
| secp256k1_sign | alloy-fast | 41955.9 [30617.0] | 41964.5 | 0.00 | 0.0 | 0 |
| secp256k1_sign | ox | 933138 [710031] | 933195 | n/a (JS) | n/a (JS) | ~314600 (heapUsed) |
| secp256k1_sign | wasm | 214234 [174329] | n/a | 0.00 | 0.0 | 0 |
| secp256k1_recover | odin | 42402.6 [35417.3] | 42412.9 | 0.00 | 0.0 | 0 |
| secp256k1_recover | alloy-default | 252800 [179183] | 252715 | 0.00 | 0.0 | 0 |
| secp256k1_recover | alloy-fast | 61421.4 [39168.4] | 61436.0 | 0.00 | 0.0 | 0 |
| secp256k1_recover | ox | 2446611 [1907765] | 2446700 | n/a (JS) | n/a (JS) | ~881184 (heapUsed) |
| secp256k1_recover | wasm | 864589 [675988] | n/a | 0.00 | 0.0 | 0 |
| rpc_logs_1 | odin | 6685.9 [5028.4] | 6687.1 | 31.00 | 5562.0 | 4133 |
| rpc_logs_1 | alloy-default | 1421.6 [874.7] | 1423.9 | 5.00 | 1376.0 | 992 |
| rpc_logs_1 | alloy-fast | 909.3 [863.0] | 909.8 | 5.00 | 1376.0 | 992 |
| rpc_logs_1 | ox | 7154.5 [4097.2] | 7168.0 | n/a (JS) | n/a (JS) | ~5664 (heapUsed) |
| rpc_logs_1 | wasm | 26377.6 [19636.5] | n/a | 31.00 | 4138.0 | 2914 |
| rpc_logs_1000 | odin | 7022368 [5552460] | 7023526 | 24014.00 | 5059089 | 3508564 |
| rpc_logs_1000 | alloy-default | 1203573 [794094] | 1203697 | 4009.00 | 953504 | 349536 |
| rpc_logs_1000 | alloy-fast | 1148896 [810207] | 1149028 | 4009.00 | 953504 | 349536 |
| rpc_logs_1000 | ox | 1654034 [1151320] | 1653400 | n/a (JS) | n/a (JS) | ~797096 (heapUsed) |
| rpc_logs_1000 | wasm | 10941732 [9667069] | n/a | 24014.00 | 3730449 | 2580180 |
| rpc_logs_4000 | odin | 36978571 [26356067] | 36981404 | 96016.00 | 20239281 | 14035540 |
| rpc_logs_4000 | alloy-default | 5301071 [3671121] | 5300119 | 16011.00 | 3816608 | 1397088 |
| rpc_logs_4000 | alloy-fast | 5379259 [3610676] | 5380221 | 16011.00 | 3816608 | 1397088 |
| rpc_logs_4000 | ox | 7246061 [5110261] | 7250667 | n/a (JS) | n/a (JS) | ~3172960 (heapUsed) |
| rpc_logs_4000 | wasm | 40216229 [32145623] | n/a | 96016.00 | 14924337 | 10322004 |
| rpc_receipt | odin | 22427.9 [14198.2] | 22433.6 | 80.00 | 16514.0 | 12477 |
| rpc_receipt | alloy-default | 5437.4 [3582.1] | 5440.2 | 21.00 | 6131.0 | 3955 |
| rpc_receipt | alloy-fast | 4718.5 [3174.6] | 4721.3 | 21.00 | 6131.0 | 3955 |
| rpc_receipt | ox | 17698.9 [7596.0] | 17730.0 | n/a (JS) | n/a (JS) | ~12232 (heapUsed) |
| rpc_receipt | wasm | 34499.3 [22572.5] | n/a | 80.00 | 11170.0 | 8802 |
| rpc_block | odin | 12559.2 [8583.5] | 12563.7 | 53.00 | 11160.0 | 7495 |
| rpc_block | alloy-default | 4154.6 [2635.0] | 4156.9 | 9.00 | 5792.0 | 3200 |
| rpc_block | alloy-fast | 4045.1 [2603.3] | 4048.3 | 9.00 | 5792.0 | 3200 |
| rpc_block | ox | 13206.7 [6645.4] | 13228.0 | n/a (JS) | n/a (JS) | ~10896 (heapUsed) |
| rpc_block | wasm | 18553.3 [14545.1] | n/a | 53.00 | 8408.0 | 5324 |
| rpc_get_balance_request | odin | 570.0 [456.1] | 570.2 | 3.61 | 334.2 | 238 |
| rpc_get_balance_request | alloy-default | 271.7 [233.0] | 271.8 | 1.00 | 128.0 | 128 |
| rpc_get_balance_request | alloy-fast | 251.2 [216.5] | 251.3 | 1.00 | 128.0 | 128 |
| rpc_get_balance_request | ox | 1277.5 [921.5] | 1278.6 | n/a (JS) | n/a (JS) | ~896 (heapUsed) |
| rpc_get_balance_request | wasm | 1095.0 [852.2] | n/a | 3.61 | 334.2 | 238 |
| userop_v08_hash | odin | 11377.0 [7789.3] | 11380.8 | 0.00 | 0.0 | 0 |
| userop_v08_hash | alloy-default | n/a | n/a | n/a | n/a | n/a |
| userop_v08_hash | alloy-fast | n/a | n/a | n/a | n/a | n/a |
| userop_v08_hash | ox | 98927.2 [77110.3] | 98934.5 | n/a (JS) | n/a (JS) | ~32104 (heapUsed) |
| userop_v08_hash | wasm | 21804.3 [18159.1] | n/a | 0.00 | 0.0 | 0 |

### Native-CPU builds (separate)

Native-CPU builds (separate from baseline)
| Row | Impl | Time ns/op median [min] | CPU ns/op median | Allocs/op | Bytes/op | Peak bytes |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| keccak_32 | odin-native | 1240.1 [882.4] | 1240.5 | 0.00 | 0.0 | 0 |
| keccak_32 | alloy-default-native | 588.1 [387.0] | 588.2 | 0.00 | 0.0 | 0 |
| keccak_68 | odin-native | 1233.6 [897.1] | 1233.9 | 0.00 | 0.0 | 0 |
| keccak_68 | alloy-default-native | 524.0 [402.1] | 524.0 | 0.00 | 0.0 | 0 |
| keccak_4096 | odin-native | 35448.3 [27785.7] | 35458.5 | 0.00 | 0.0 | 0 |
| keccak_4096 | alloy-default-native | 15968.4 [10776.8] | 15971.0 | 0.00 | 0.0 | 0 |
| address_parse_lower | odin-native | 151.9 [103.1] | 151.9 | 0.00 | 0.0 | 0 |
| address_parse_lower | alloy-default-native | 20.6 [14.9] | 20.7 | 0.00 | 0.0 | 0 |
| address_parse_checksum | odin-native | 1835.9 [1424.6] | 1836.4 | 0.00 | 0.0 | 0 |
| address_parse_checksum | alloy-default-native | 666.1 [397.2] | 666.5 | 0.00 | 0.0 | 0 |
| address_checksum_write | odin-native | 1479.9 [1217.7] | 1480.4 | 0.00 | 0.0 | 0 |
| address_checksum_write | alloy-default-native | 596.1 [442.9] | 596.4 | 0.00 | 0.0 | 0 |
| u256_dec_read | odin-native | 96.2 [75.0] | 96.3 | 0.00 | 0.0 | 0 |
| u256_dec_read | alloy-default-native | 70.1 [49.8] | 70.1 | 0.00 | 0.0 | 0 |
| u256_hex_read | odin-native | 21.1 [18.0] | 21.1 | 0.00 | 0.0 | 0 |
| u256_hex_read | alloy-default-native | 31.0 [23.3] | 31.1 | 0.00 | 0.0 | 0 |
| u256_dec_write | odin-native | 183.1 [167.8] | 183.3 | 0.00 | 0.0 | 0 |
| u256_dec_write | alloy-default-native | 122.3 [73.1] | 122.3 | 1.00 | 28.0 | 78 |
| u256_hex_write | odin-native | 170.9 [126.3] | 170.9 | 0.00 | 0.0 | 0 |
| u256_hex_write | alloy-default-native | 106.0 [69.1] | 106.1 | 1.61 | 18.6 | 66 |
| erc20_encode_static | odin-native | 256.5 [225.2] | 256.6 | 1.00 | 68.0 | 68 |
| erc20_encode_static | alloy-default-native | 83.3 [75.6] | 83.4 | 1.00 | 68.0 | 68 |
| erc20_encode_dynamic | odin-native | 1318.7 [1201.6] | 1317.8 | 1.00 | 68.0 | 68 |
| erc20_encode_dynamic | alloy-default-native | 1461.0 [1001.2] | 1461.3 | 11.00 | 1228.0 | 830 |
| erc20_decode_static | odin-native | 234.9 [169.8] | 207.8 | 1.00 | 96.0 | 96 |
| erc20_decode_static | alloy-default-native | 10.1 [8.3] | 10.2 | 0.00 | 0.0 | 0 |
| erc20_decode_dynamic | odin-native | 1548.4 [1155.3] | 1545.4 | 1.00 | 96.0 | 96 |
| erc20_decode_dynamic | alloy-default-native | 1451.2 [954.8] | 1451.5 | 10.00 | 1240.0 | 830 |
| tuple_array_encode | odin-native | 2300.7 [1863.8] | 2301.6 | 4.00 | 1192.0 | 808 |
| tuple_array_encode | alloy-default-native | 1660.8 [1260.9] | 1661.4 | 7.00 | 1448.0 | 928 |
| tuple_array_decode | odin-native | 2268.9 [1885.6] | 2265.9 | 13.02 | 1468.7 | 977 |
| tuple_array_decode | alloy-default-native | 1005.4 [799.5] | 1006.3 | 12.00 | 1713.0 | 1193 |
| tx1559_encode | odin-native | 548.6 [472.4] | 548.8 | 1.00 | 181.0 | 181 |
| tx1559_encode | alloy-default-native | 400.9 [298.3] | 401.1 | 1.00 | 181.0 | 181 |
| tx1559_decode | odin-native | 1534.8 [1005.7] | 1535.6 | 2.00 | 249.0 | 249 |
| tx1559_decode | alloy-default-native | 603.3 [425.8] | 604.1 | 2.00 | 249.0 | 249 |
| tx1559_hash | odin-native | 3250.5 [2205.8] | 3251.4 | 1.00 | 181.0 | 181 |
| tx1559_hash | alloy-default-native | 1238.9 [836.0] | 1239.5 | 1.00 | 181.0 | 181 |
| tx7702_encode | odin-native | 962.0 [757.2] | 962.4 | 1.00 | 211.0 | 211 |
| tx7702_encode | alloy-default-native | 605.8 [417.1] | 606.4 | 1.00 | 211.0 | 211 |
| eip712_permit_hash | odin-native | 14990.6 [9763.3] | 14995.6 | 12.00 | 1004.0 | 248 |
| eip712_permit_hash | alloy-default-native | 7886.1 [4863.2] | 7887.6 | 32.00 | 3532.0 | 1496 |
| eip712_mail_hash | odin-native | 19914.4 [14973.8] | 19921.8 | 18.00 | 1340.0 | 312 |
| eip712_mail_hash | alloy-default-native | 12265.1 [7706.2] | 12266.7 | 61.00 | 4521.0 | 2213 |
| secp256k1_sign | odin-native | 30730.1 [24164.9] | 30739.7 | 0.00 | 0.0 | 0 |
| secp256k1_sign | alloy-default-native | 152599 [112413] | 152609 | 0.00 | 0.0 | 0 |
| secp256k1_recover | odin-native | 54653.2 [38029.3] | 54677.3 | 0.00 | 0.0 | 0 |
| secp256k1_recover | alloy-default-native | 220067 [157662] | 220084 | 0.00 | 0.0 | 0 |
| rpc_logs_1 | odin-native | 8018.0 [4866.4] | 8012.8 | 31.00 | 5562.0 | 4133 |
| rpc_logs_1 | alloy-default-native | 1339.5 [846.8] | 1340.7 | 5.00 | 1376.0 | 992 |
| rpc_logs_1000 | odin-native | 7963577 [5870878] | 7960704 | 24014.00 | 5059089 | 3508564 |
| rpc_logs_1000 | alloy-default-native | 1112066 [765509] | 1112242 | 4009.00 | 953504 | 349536 |
| rpc_logs_4000 | odin-native | 35583501 [28587016] | 35586125 | 96016.00 | 20239281 | 14035540 |
| rpc_logs_4000 | alloy-default-native | 4587655 [3489022] | 4586280 | 16011.00 | 3816608 | 1397088 |
| rpc_receipt | odin-native | 16838.5 [14218.4] | 16845.1 | 80.00 | 16514.0 | 12477 |
| rpc_receipt | alloy-default-native | 5356.0 [3217.2] | 5363.9 | 21.00 | 6131.0 | 3955 |
| rpc_block | odin-native | 11092.9 [8360.0] | 11096.0 | 53.00 | 11160.0 | 7495 |
| rpc_block | alloy-default-native | 3919.3 [2549.9] | 3921.6 | 9.00 | 5792.0 | 3200 |
| rpc_get_balance_request | odin-native | 504.0 [450.6] | 504.1 | 3.61 | 334.2 | 238 |
| rpc_get_balance_request | alloy-default-native | 251.6 [220.5] | 251.7 | 1.00 | 128.0 | 128 |
| userop_v08_hash | odin-native | 12345.5 [7979.9] | 12350.5 | 0.00 | 0.0 | 0 |
| userop_v08_hash | alloy-default-native | n/a | n/a | n/a | n/a | n/a |

### Loss summary printed by the driver

Rows where Odin native baseline is slower than the fastest competitor (ratio Odin / fastest, largest first):
- erc20_decode_static: 17.14x (odin 233.4 ns vs alloy-default 13.6 ns)
- rpc_logs_1: 7.35x (odin 6685.9 ns vs alloy-fast 909.3 ns)
- rpc_logs_4000: 6.98x (odin 36978571 ns vs alloy-default 5301071 ns)
- address_parse_lower: 6.14x (odin 136.4 ns vs alloy-fast 22.2 ns)
- rpc_logs_1000: 6.11x (odin 7022368 ns vs alloy-fast 1148896 ns)
- rpc_receipt: 4.75x (odin 22427.9 ns vs alloy-fast 4718.5 ns)
- tx1559_decode: 3.52x (odin 1666.9 ns vs alloy-default 473.1 ns)
- address_parse_checksum: 3.34x (odin 1618.5 ns vs alloy-fast 484.4 ns)
- rpc_block: 3.10x (odin 12559.2 ns vs alloy-fast 4045.1 ns)
- tuple_array_decode: 2.91x (odin 2490.6 ns vs alloy-fast 856.6 ns)
- erc20_encode_static: 2.83x (odin 236.0 ns vs alloy-fast 83.4 ns)
- tx1559_hash: 2.54x (odin 2878.1 ns vs alloy-default 1131.0 ns)
- rpc_get_balance_request: 2.27x (odin 570.0 ns vs alloy-fast 251.2 ns)
- address_checksum_write: 2.25x (odin 1265.8 ns vs alloy-fast 561.8 ns)
- keccak_4096: 2.25x (odin 32477.3 ns vs alloy-fast 14425.3 ns)
- keccak_32: 2.17x (odin 1144.5 ns vs alloy-fast 527.1 ns)
- keccak_68: 1.98x (odin 1032.7 ns vs alloy-fast 520.5 ns)
- eip712_mail_hash: 1.67x (odin 18583.3 ns vs alloy-fast 11147.3 ns)
- u256_dec_write: 1.65x (odin 208.7 ns vs alloy-default 126.5 ns)
- tx1559_encode: 1.56x (odin 624.1 ns vs alloy-fast 399.5 ns)
- u256_hex_write: 1.51x (odin 161.9 ns vs alloy-fast 107.6 ns)
- u256_dec_read: 1.49x (odin 99.4 ns vs alloy-fast 66.9 ns)
- tuple_array_encode: 1.47x (odin 2313.8 ns vs alloy-default 1576.9 ns)
- eip712_permit_hash: 1.47x (odin 11157.5 ns vs alloy-fast 7615.7 ns)
- tx7702_encode: 1.31x (odin 783.5 ns vs alloy-default 599.7 ns)

Rows where Odin WASM is slower than Ox (browser comparison, ratio WASM / Ox):
- rpc_logs_1000: 6.62x (wasm 10941732 ns vs ox 1654034 ns)
- rpc_logs_4000: 5.55x (wasm 40216229 ns vs ox 7246061 ns)
- rpc_logs_1: 3.69x (wasm 26377.6 ns vs ox 7154.5 ns)
- u256_dec_read: 3.11x (wasm 842.1 ns vs ox 270.4 ns)
- rpc_receipt: 1.95x (wasm 34499.3 ns vs ox 17698.9 ns)
- rpc_block: 1.40x (wasm 18553.3 ns vs ox 13206.7 ns)
- u256_dec_write: 1.23x (wasm 485.5 ns vs ox 393.7 ns)
- keccak_68: 1.03x (wasm 2199.8 ns vs ox 2126.7 ns)

### Binary sizes (stripped minimal sign-and-encode-transfer program)

Minimal "sign and encode a transfer" binary sizes (stripped):
- odin native stripped: 459632 bytes (448.9 KiB)
- odin wasm stripped (custom sections removed): 383763 bytes (374.8 KiB)
- Rust Alloy default native stripped: 466856 bytes (455.9 KiB)
- Ox bundled JS (bun --minify): 85091 bytes (83.1 KiB)

### Evidence for each lost row (largest ratio first)

Source lines are from `git archive HEAD` (`build/compare/base/lib`). Profiler
scratch programs live in `/tmp/opencode/evm-run/T21/prof` and `prof2` (not
committed); `prof` measures RPC envelope / njson scan / DOM parse phases,
`prof2` measures isolated Odin subcomponents. Perf events and ptrace are
blocked in this environment (`perf_event_paranoid=4`, `ptrace_scope=1`), so
evidence is phase decomposition plus allocation counters and source
inspection.

- `erc20_decode_static` 17.14x — generic ABI decode allocates a heap
  `[]Abi_Value` (1 alloc, 96 B/op; Alloy `sol!` uses a stack struct, 0 alloc)
  and dispatches union branches; `prof2` isolates `decode_call` at 331 ns vs
  Alloy 14 ns; `abi/decode.odin:107-124,426-441`.
- `rpc_logs_1` 7.35x — `prof`: DOM parse 3.07 us + envelope 0.59 us + njson
  scan 0.60 us of the 6.69 us row; 31 allocs/op vs Alloy 5; `rpc/decode.odin:30-40`
  builds a `core:encoding/json` DOM; Alloy streams `serde_json`. The Odin row
  also includes the public client request/response-copy path.
- `rpc_logs_4000` 6.98x — `prof`: DOM parse+destroy 22.6 ms of the 37.0 ms
  row (61% under this run's load); njson scan 1.4 ms, envelope 1.7 ms; 96,016
  allocs/op (24/log) vs Alloy 16,011 (4/log); peak 14.0 MB vs 1.4 MB.
- `address_parse_lower` 6.14x — `prof2`: `hex_decode_buf` 100 ns plus the
  separate 40-char lowercase/uppercase scan 42.5 ns (whole row 136 ns);
  `types/types.odin:103-119` and `types.odin:67-79` use per-nibble switch
  branches and two passes; Alloy parses in 22 ns with a table-driven path.
- `rpc_logs_1000` 6.11x — same DOM cause: DOM parse 4.89 ms of the 7.0 ms
  row; 24,014 allocs/op vs Alloy 4,009; peak 3.5 MB vs 0.35 MB.
- `rpc_receipt` 4.75x — `prof`: DOM parse 8.86 us of the 22.4 us row (40%),
  80 allocs/op vs Alloy 21, peak 12.5 KB vs 4.0 KB; DOM decoder.
- `tx1559_decode` 3.52x — allocations match Alloy exactly (2 allocs, 249 B
  peak); `prof2` decode 979 ns vs encode 475 ns for the same 181 B; per-field
  RLP decode and 32-byte word copies in `tx/decode.odin:38,427-493` vs Alloy's
  macro-generated decoder.
- `address_parse_checksum` 3.34x — `prof2`: keccak(40 B) 1.21 us and
  `address_checksum_hex` 1.45 us of the 1.62 us row; scalar Odin keccak
  (`types/keccak.odin:7-12`) vs Alloy fast `keccak-asm`; checksum path
  `types/address.odin:21-43,60-90`.
- `rpc_block` 3.10x — `prof`: DOM parse 5.62 us of the 12.6 us row; 53
  allocs/op vs Alloy 9; DOM decoder plus the public client request/copy path.
- `tuple_array_decode` 2.91x — `prof2`: parse_type of the nested tuple[] is
  390 ns/op; the rest is recursive generic decode allocating per nested
  array/tuple/bytes (13 allocs, 977 B peak vs Alloy 12 allocs/1193 B, so
  allocator volume is not the gap); `abi/decode.odin:262-297`.
- `erc20_encode_static` 2.83x — same 1 alloc/68 B as Alloy; `prof2`
  `encode_call_selector` 314 ns (validation 13 ns) vs Alloy 83 ns; generic
  two-pass count+write `Seq_View`/union dispatch in `abi/encode.odin:225-310`
  and `encode_writer.odin`.
- `tx1559_hash` 2.54x — `prof2`: `signed_tx_encode` 475 ns + keccak(181 B)
  2.1-2.4 us; Alloy hash 1.13 us = encode ~400 ns + keccak ~0.73 us; both
  keccak backend and generic RLP encoder contribute.
- `rpc_get_balance_request` 2.27x — `prof2`: fresh `strings.Builder` 290 ns
  vs pre-reserved 256-byte builder 176 ns; 3.61 allocs/334 B per op vs Alloy
  1 alloc/128 B; `request_begin` writes without reserving
  (`net/jsonrpc/json_write.odin:244-263`).
- `address_checksum_write` 2.25x — `prof2`: `address_to_checksum_buf` 1.67 us,
  of which keccak(40 B) is 1.21 us (72%); plus a 40-byte copy loop
  (`address.odin:128-136`); same keccak backend gap.
- `keccak_4096` 2.25x — scalar pure-Odin `core:crypto/legacy/keccak`
  (`types/keccak.odin:7-12`) vs Alloy fast `keccak-asm`
  (`alloy-primitives/src/utils/mod.rs:211-227`) and default RustCrypto sha3;
  `prof2` keccak 40 B = 1.2 us, 181 B = 2.1-2.4 us.
- `keccak_32` 2.17x and `keccak_68` 1.98x — same scalar keccak backend.
- `eip712_mail_hash` 1.67x — `prof2`: mail signing hash 18.6 us, mail
  hash_struct 10 us; keccak backend is slower; Odin uses 18 allocs/1.3 KB vs
  Alloy 61 allocs/4.5 KB, so allocation count is not the bottleneck; generic
  union encoding and per-struct concat allocation
  (`eip712/encode.odin:200-250,412-443`).
- `u256_dec_write` 1.65x — repeated `u256_div_rem_u64` by 10^19 (up to 5
  chunks) and padded digit divisions (`types/u256_fmt.odin:228-259`,
  `types/u256.odin:300`); `prof2` 78-digit value 179 ns vs Alloy 148 ns;
  Odin 0 alloc vs Alloy 1 alloc/28 B.
- `tx1559_encode` 1.56x — `prof2`: encode 475 ns vs encode_buf 426 ns
  (malloc ~49 ns); Alloy fast 400 ns; remainder is generic layout length pass
  + switch-driven RLP field writes (`tx/encode.odin:173-230,402-476`).
- `u256_hex_write` 1.51x — converts full 32-byte big-endian then encodes a
  64-byte hex temp, computes trimmed length and copies skipping a nibble
  (`types/u256_fmt.odin:121-155`); `prof2` 220 ns vs Alloy 108 ns; Odin 0
  alloc vs Alloy ~1.6 allocs/66 B.
- `u256_dec_read` 1.49x — per-digit 256-bit multiply-add
  (`u256_fmt.odin:30,172-194`); `prof2` 78-digit value 106 ns vs Alloy 67 ns;
  both zero-alloc.
- `tuple_array_encode` 1.47x — `prof2` parse_type 390 ns/op plus generic
  validation/two-pass recursive encode (`abi/encode.odin:147-225`); 4
  allocs/1.2 KB vs Alloy 7 allocs/1.4 KB, similar memory.
- `eip712_permit_hash` 1.47x — `prof2`: permit signing hash 11.2 us; keccak
  backend plus generic union encoding; Odin 12 allocs/1.0 KB vs Alloy 32
  allocs/3.5 KB.
- `tx7702_encode` 1.31x — same generic two-pass RLP layout/write as
  `tx1559_encode` (`tx/encode.odin:193-230,378-476`); 1 alloc/211 B peak is
  identical to Alloy; `prof2` shows encode vs encode_buf allocation is only
  ~49 ns; remaining cost is layout/write loops.

Rows Odin did not lose: `u256_hex_read` 0.71x; `erc20_encode_dynamic` 0.87x
and `erc20_decode_dynamic` 0.88x (Alloy runtime type/ABI parse costs more than
Odin's parse_type + scalar selector keccak, Ox parses the full signature per
call); `secp256k1_sign` 0.67x vs Alloy fast (0.15x vs Alloy default k256, 0.03x
vs Ox); `secp256k1_recover` 0.69x vs Alloy fast (0.17x vs default k256, 0.02x
vs Ox); `userop_v08_hash` 0.12x vs Ox (Alloy n/a). Odin WASM loses to Ox mainly
on the same DOM RPC rows (`rpc_logs_1000`, `rpc_logs_4000`, `rpc_logs_1`),
`u256_dec_read`, `rpc_receipt` and `rpc_block`; see the driver loss list above.
