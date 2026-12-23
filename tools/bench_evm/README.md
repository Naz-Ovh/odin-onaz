# bench_evm

Release benchmark for the EVM hot paths in `chain/evm/types`, `chain/evm/abi`,
`chain/evm/tx`, `chain/evm/client`, `chain/evm/eip5792` and `crypto/webauthn`:
address parsing (plain and EIP-55 checksummed), U256 JSON-RPC QUANTITY
parse/format, Keccak-256 over 68 bytes, ERC-20 `transfer(address,uint256)`
calldata encode/decode, signed EIP-1559/EIP-7702 transaction encode/decode,
ERC-4337 v0.8 UserOperation pack/hash and bundler JSON encoding, Multicall3
16-call encode/borrowed decode, EIP-5792 `wallet_sendCalls` JSON encoding, and
WebAuthn "none" registration plus ES256 assertion verification.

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
| `Abi_Decode_Transfer` | `abi.decode_call` on 8 ERC-20 transfer calldata fixtures | 50,000 |
| `Tx_Decode_Eip1559_Signed` | `tx.signed_tx_decode` on a signed EIP-1559 raw tx | 20,000 |
| `Tx_Encode_Eip7702_Signed` | `tx.signed_tx_encode` on a signed EIP-7702 tx with access and auth lists | 20,000 |
| `UserOp_Pack_Hash_V08` | `client.user_operation_pack_fields` + `client.user_operation_hash` on a v0.8 op | 10,000 |
| `Bundler_Request_Encode_Buf` | `client.bundler_request_send_params_buf` zero-heap encode | 50,000 |
| `Multicall3_16_Encode_Decode` | `client.multicall3_aggregate3_calldata_buf` + `client.multicall3_decode_aggregate3_view` on 16 calls/results | 20,000 |
| `Eip5792_Send_Calls_Encode` | `eip5792.wallet_send_calls_params_json` on 4 calls with capabilities | 20,000 |
| `WebAuthn_Reg_And_Verify_ES256` | `webauthn.verify_registration_none` + `webauthn.verify_assertion` ES256 | 500 |

Allocation rows use 1,000 iterations each. `WebAuthn_Reg_And_Verify_ES256`
runs one registration verification and one assertion verification per
iteration in both passes. Fixtures are fixed in `main.odin` and
`workloads_extended.odin`; the timed loops cycle through small pools (or mutate
one scalar input byte/field) so loop-invariant hoisting cannot remove work.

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
`f3f66f14de280e40`, `signed_tx_encode_eip1559` `e66d3e9ebec3ce72`,
`Abi_Decode_Transfer` `6c01dfaf11b7e8fb`, `Tx_Decode_Eip1559_Signed`
`a06aaf7386145877`, `Tx_Encode_Eip7702_Signed` `22ef23bb95d6f952`,
`UserOp_Pack_Hash_V08` `39dbf143d5fe374c`, `Bundler_Request_Encode_Buf`
`3a1aa7b38585efc2`, `Multicall3_16_Encode_Decode` `a009d3f63b9fa0a7`,
`Eip5792_Send_Calls_Encode` `7ed6f693ff0d468f`,
`WebAuthn_Reg_And_Verify_ES256` `521cff26b42d896a`.

## Expanded suite baseline (2026-12-23)

Linux 7.3.0-15-generic x86_64, Intel Core i3-10100, Odin
`dev-2026-12-nightly:709b1cf`, Node v26.14.0, build flags
`-o:speed -lto:thin -min-link-libs -collection:onaz=lib` (with the
`make_overlay.cjs` test-exclusion overlay for `js_wasm32`). Three sequential
runs per target on an unpinned shared host; values are medians with min-max
ranges in parentheses. Native `cpu_ns_op` is process CPU time on Linux; WASM
reports `n/a`. The `js_wasm32` binary was 711,954 bytes. All 15 checksums
matched between native and WASM on every run.

| Operation | Iterations | Native wall ns/op | Native CPU ns/op | `js_wasm32` wall ns/op |
| --- | ---: | ---: | ---: | ---: |
| `address_from_hex_lower` | 1,000,000 | 102.422 (101.478-103.155) | 102.230 (101.438-103.109) | 110.777 (91.911-124.811) |
| `address_from_hex_checksum` | 1,000,000 | 776.306 (769.717-777.907) | 775.236 (769.695-777.846) | 1126.254 (1074.349-1213.387) |
| `u256_from_quantity_hex` | 1,000,000 | 17.346 (17.303-17.603) | 17.346 (17.303-17.604) | 39.128 (36.279-51.854) |
| `u256_to_quantity_hex_buf` | 1,000,000 | 128.137 (125.924-131.423) | 127.924 (125.921-131.428) | 47.221 (43.973-48.220) |
| `keccak256_68B` | 100,000 | 860.524 (859.414-862.948) | 860.531 (859.424-862.671) | 1580.334 (1578.341-1934.463) |
| `abi_encode_transfer` | 50,000 | 1026.555 (1019.431-1060.853) | 1026.580 (1019.331-1060.720) | 2080.155 (1865.339-2110.325) |
| `signed_tx_encode_eip1559` | 20,000 | 312.687 (307.341-340.794) | 312.723 (307.349-340.846) | 755.170 (722.001-837.710) |
| `Abi_Decode_Transfer` | 50,000 | 174.175 (174.014-181.742) | 174.180 (174.023-181.761) | 274.370 (255.703-373.858) |
| `Tx_Decode_Eip1559_Signed` | 20,000 | 510.843 (507.088-513.061) | 510.857 (507.105-513.101) | 725.088 (652.223-806.321) |
| `Tx_Encode_Eip7702_Signed` | 20,000 | 446.471 (446.265-466.085) | 446.485 (446.268-466.134) | 919.516 (894.516-966.004) |
| `UserOp_Pack_Hash_V08` | 10,000 | 7834.710 (7809.218-8075.694) | 7834.046 (7809.331-8075.859) | 14451.535 (14082.561-14953.867) |
| `Bundler_Request_Encode_Buf` | 50,000 | 585.015 (577.446-711.484) | 584.919 (577.449-711.533) | 1137.841 (1123.326-1144.204) |
| `Multicall3_16_Encode_Decode` | 20,000 | 1415.707 (1404.991-1754.010) | 1415.752 (1405.012-1754.075) | 3637.085 (3375.065-4358.619) |
| `Eip5792_Send_Calls_Encode` | 20,000 | 857.656 (856.732-1054.532) | 857.695 (856.502-1054.604) | 1137.269 (1122.854-1263.428) |
| `WebAuthn_Reg_And_Verify_ES256` | 500 | 261880.510 (261379.568-313201.850) | 261869.788 (261367.144-313202.274) | 1187089.828 (1165379.202-1242959.450) |

Allocation pass (identical on native and `js_wasm32`, 1,000 iterations each):

| Operation | allocs/op | requested bytes/op | peak tracked bytes | leaks/bad frees |
| --- | ---: | ---: | ---: | ---: |
| `address_from_hex_lower` | 0 | 0 | 0 | 0/0 |
| `address_from_hex_checksum` | 0 | 0 | 0 | 0/0 |
| `u256_from_quantity_hex` | 0 | 0 | 0 | 0/0 |
| `u256_to_quantity_hex_buf` | 0 | 0 | 0 | 0/0 |
| `keccak256_68B` | 0 | 0 | 0 | 0/0 |
| `abi_encode_transfer` | 1 | 68 | 68 | 0/0 |
| `signed_tx_encode_eip1559` | 1 | 181 | 181 | 0/0 |
| `Abi_Decode_Transfer` | 1 | 96 | 96 | 0/0 |
| `Tx_Decode_Eip1559_Signed` | 1 | 68 | 68 | 0/0 |
| `Tx_Encode_Eip7702_Signed` | 1 | 272 | 272 | 0/0 |
| `UserOp_Pack_Hash_V08` | 0 | 0 | 0 | 0/0 |
| `Bundler_Request_Encode_Buf` | 0 | 0 | 0 | 0/0 |
| `Multicall3_16_Encode_Decode` | 0 | 0 | 0 | 0/0 |
| `Eip5792_Send_Calls_Encode` | 1 | 509 | 509 | 0/0 |
| `WebAuthn_Reg_And_Verify_ES256` | 0 | 0 | 0 | 0/0 |

The zero-heap paths above (`UserOp_Pack_Hash_V08`,
`Bundler_Request_Encode_Buf`, `Multicall3_16_Encode_Decode`,
`WebAuthn_Reg_And_Verify_ES256`) report zero tracked allocations and zero
tracked bytes in the separate allocation pass. Timing and allocation numbers
are single-process measurements on an unpinned shared host; compare spreads
and do not treat them as cross-host rankings.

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
