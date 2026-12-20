# bench_evm

Release benchmark for the EVM hot paths in `chain/evm/types`, `chain/evm/abi`
and `chain/evm/tx`: address parsing (plain and EIP-55 checksummed), U256
JSON-RPC QUANTITY parse/format, Keccak-256 over 68 bytes, ERC-20
`transfer(address,uint256)` calldata encoding, and signed EIP-1559 transaction
encoding.

The tool has no runtime options and uses fixed iteration counts so runs on
native and `js_wasm32` are comparable. Timing and allocation tracking are
separate passes:

- **Timing** calls the public API with the normal allocator, including the
  caller's `delete` for returned slices. Native Linux reports wall-clock time
  and process CPU time (`CLOCK_PROCESS_CPUTIME_ID`). Other targets report wall
  clock only (`cpu_ns_op=n/a`).
- **Allocations** run afterward for 1,000 operations under
  `core:mem.Tracking_Allocator`; for APIs that allocate through
  `context.allocator` the tracking allocator is installed as `context.allocator`
  during that pass. Each row reports total allocations, requested bytes, peak
  tracked live bytes, and checks that nothing leaked or bad-freed.
- **Checksums** are FNV-1a/64 over deterministic fixture outputs. Both targets
  assert the same hard-coded table, and the timed-loop sinks also match.
  `address_from_hex_lower` and `address_from_hex_checksum` share a checksum
  because both parse the same eight addresses.

## Reproducible commands

From the repository root.

Native:

```sh
odin build tools/bench_evm -collection:onaz=lib -o:speed -lto:thin -min-link-libs -out:/tmp/bench_evm_native
/usr/bin/time -v /tmp/bench_evm_native
```

`js_wasm32` (Odin compiles `*_test.odin` files too, and tests import
`core:testing -> core:os`, unsupported on js/wasm; `make_overlay.cjs` writes
the same test-exclusion overlay the gate uses):

```sh
node tools/bench_evm/make_overlay.cjs /tmp/bench_evm_overlay.json
odin build tools/bench_evm -collection:onaz=lib -overlay:/tmp/bench_evm_overlay.json -target:js_wasm32 -o:speed -lto:thin -min-link-libs -out:/tmp/bench_evm.wasm
/usr/bin/time -v node tools/bench_evm/run_node.cjs /tmp/bench_evm.wasm
```

Strict check of the tool (native, and js_wasm32 with the overlay):

```sh
odin check tools/bench_evm -collection:onaz=lib -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors
odin check tools/bench_evm -collection:onaz=lib -overlay:/tmp/bench_evm_overlay.json -target:js_wasm32 -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors
```

The Node runner uses Odin's `core/sys/wasm/js/odin.js` runtime and finds it
through `ODIN_ROOT` or `odin root`. No `core:os` import appears in the Odin
harness; the only OS-specific file is the Linux process-CPU helper.

## Workloads and iteration counts

| Row | Operation | Timing iterations |
| --- | --- | ---: |
| `address_from_hex_lower` | `types.address_from_hex` on 8 lowercase addresses | 1,000,000 |
| `address_from_hex_checksum` | `types.address_from_hex` on 8 EIP-55 mixed-case addresses | 1,000,000 |
| `u256_from_quantity_hex` | `types.u256_from_quantity_hex` on 8 canonical quantities | 1,000,000 |
| `u256_to_quantity_hex_buf` | `types.u256_to_quantity_hex_buf` on the same 8 quantities | 1,000,000 |
| `keccak256_68B` | `types.keccak256` on a mutable 68-byte buffer | 100,000 |
| `abi_encode_transfer` | `abi.encode_call("transfer(address,uint256)", ...)` varying address/amount | 50,000 |
| `signed_tx_encode_eip1559` | `tx.signed_tx_encode` on a signed EIP-1559 tx with 68-byte input | 20,000 |

Allocation rows use 1,000 iterations each. Fixtures are fixed in
`main.odin`; the timed loops cycle through small pools (or mutate one input
byte for Keccak) so loop-invariant hoisting cannot remove the work.

## Measurement limits

- Internal `cpu_ns_op` covers only the timed loop on Linux; other native
  platforms and `js_wasm32` report `n/a`. `/usr/bin/time -v` process CPU and
  peak RSS cover the whole process, including startup, fixture setup, timing
  and the allocation pass.
- Peak RSS is process-level. Native RSS includes the binary and fixtures, not
  just the library's allocations. On `js_wasm32`, Node's and V8's RSS dominate
  the number and wasm linear memory is not isolated.
- Tracked allocations cover only the calls inside the allocation pass; they
  exclude process/runtime overhead, fixture storage, and the tracking map's
  own bookkeeping. `peak_bytes` is the maximum tracked live bytes at one time,
  not the process high-water mark.
- Timings are single-threaded wall/process CPU per completed operation on an
  unpinned shared host. Run repeatedly and use the spread; do not compare
  across different hosts or workloads as a ranking.

## Recorded baseline (2026-12-21)

Linux 7.3.0 amd64, Intel Core i3-10100, Ubuntu 26.10, Odin
`dev-2026-12-nightly:709b1cf`, Node v26.14.0, build flags
`-o:speed -lto:thin -min-link-libs -collection:onaz=lib`. Three sequential runs
per target on an unpinned shared host; per-op values are medians with the
min–max range in parentheses.

| Operation | Native wall ns/op | Native CPU ns/op | `js_wasm32` wall ns/op |
| --- | ---: | ---: | ---: |
| `address_from_hex_lower` | 112.882 (105.279–116.618) | 112.881 | 89.159 (89.127–92.363) |
| `address_from_hex_checksum` | 886.381 (860.329–909.784) | 886.364 | 1102.657 (1087.382–1127.863) |
| `u256_from_quantity_hex` | 17.201 (16.836–19.693) | 17.203 | 37.396 (36.454–40.009) |
| `u256_to_quantity_hex_buf` | 131.102 (131.088–148.617) | 131.104 | 38.830 (38.644–39.648) |
| `keccak256_68B` | 874.129 (872.962–932.287) | 874.153 | 1463.737 (1456.195–1633.510) |
| `abi_encode_transfer` | 1365.754 (1351.083–1392.876) | 1365.661 | 2022.369 (2015.731–2056.371) |
| `signed_tx_encode_eip1559` | 708.071 (659.521–713.426) | 708.104 | 1026.620 (968.165–1046.456) |

Allocation pass (identical on native and `js_wasm32`, 1,000 iterations each):

| Operation | allocs/op | requested bytes/op | peak tracked bytes | leaks/bad frees |
| --- | ---: | ---: | ---: | ---: |
| `address_from_hex_lower` | 0 | 0 | 0 | 0/0 |
| `address_from_hex_checksum` | 0 | 0 | 0 | 0/0 |
| `u256_from_quantity_hex` | 0 | 0 | 0 | 0/0 |
| `u256_to_quantity_hex_buf` | 0 | 0 | 0 | 0/0 |
| `keccak256_68B` | 0 | 0 | 0 | 0/0 |
| `abi_encode_transfer` | 7 | 368 | 216 | 0/0 |
| `signed_tx_encode_eip1559` | 6 | 665 | 565 | 0/0 |

Whole-process `/usr/bin/time -v` medians (ranges over 3 runs): native user CPU
1.31 s (1.29–1.37 s), system CPU 0.00 s, max RSS 2,344 KiB (2,284–2,344);
`js_wasm32` Node user CPU 1.61 s (1.61–1.66 s), system CPU 0.01 s, max RSS
63,356 KiB (63,316–63,416). The wasm binary was 298,386 bytes.

Output checksums (FNV-1a/64, asserted on both targets):
`address_from_hex_*` `50c135b2830b0845`, `u256_from_quantity_hex`
`5236b4e3aaa0f37b`, `u256_to_quantity_hex_buf` `bc3231cb4496bc10`,
`keccak256_68B` `e911791d1dc01b49`, `abi_encode_transfer`
`f3f66f14de280e40`, `signed_tx_encode_eip1559` `e66d3e9ebec3ce72`.

## ABI transfer comparison

On the same machine, pin both release builds to logical CPU 3 with
`taskset -c 3`. Run the old and new encoders in order A, B, B, A three
times per target. Each cell shows median wall time in ns/op (min–max)
over six runs of `abi_encode_transfer`. All runs matched the checksum above.

| Target | Original encoder | Exact-size encoder |
| --- | ---: | ---: |
| Native | 1387 (1341–1462) | 1032 (1018–1566) |
| WASM in Node | 2229 (2197–2397) | 1969 (1957–1982) |

The native ranges overlap. Both targets reduced allocations per call from
7 to 1, requested bytes from 368 to 68, and peak tracked bytes from 216
to 68. The timing includes allocation and cleanup of the owned result.

## Signed EIP-1559 comparison

Using the same alternating six-run protocol for `signed_tx_encode_eip1559`:

| Metric (ns/op) | Original encoder | Exact-size encoder |
| --- | ---: | ---: |
| Native wall | 629 (620–806) | 465 (452–475) |
| Native process CPU | 627 (619–803) | 463 (452–474) |
| WASM in Node, wall | 1362 (1344–1418) | 1177 (1123–1267) |

Both targets matched checksum `e66d3e9ebec3ce72`. Per operation, allocations
fell from 6 to 1, requested bytes from 665 to 181, and peak tracked bytes
from 565 to 181. This measures serialization of an already signed transaction.
