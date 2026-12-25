# onaz:chain/chain/evm/types

Zero-dependency, stack-allocated, high-performance EVM primitive types
for Odin: `U256`, `I256`, `Address` (EIP-55 checksum), `Hash`,
`Signature` (EIP-155 / EIP-2 normalisation), Ethereum Keccak-256, and
wei/gwei/ether unit parsing and formatting. Used by wallet and client
packages; this package imports only `core:` (no `foreign`, no OS APIs),
so it builds identically on every platform.

Import it as `import "onaz:chain/chain/evm/types"` with `-collection:onaz=.`.

## Example

```odin
import "onaz:chain/chain/evm/types"

one_ether, err := types.parse_units("1.0", u8(types.Unit.Ether))
addr := types.address_from_uncompressed_pubkey(pub64)
cs := types.address_to_checksum(addr) // caller frees with delete(cs)
```

## API

- Types: `U256` / `I256` (little-endian `[4]u64` limbs; `{}` is zero),
  `Address` (`[20]u8`), `Hash` (`[32]u8`), `Bloom` (`[256]u8`),
  `Signature{r, s, y_parity}`, `Unit` (Wei=0 .. Ether=18), and the
  shared `Error` enum. Constants: `U256_ZERO/MAX`, `I256_MIN/MAX`,
  `ADDRESS_ZERO`, `HASH_ZERO`, `BLOOM_ZERO`, `SECP256K1_N`,
  `SECP256K1_HALF_N`.
- Keccak-256 (`keccak.odin`): `keccak256(data)`, `keccak256_multi(parts..)`
  on `onaz:crypto/keccak256` (original `0x01` padding, not NIST SHA-3).
- U256 (`u256.odin`): constructors/conversions (u64/u128/be/le slices,
  RLP `u256_be_trimmed_len`), comparisons, wrapping/checked/overflowing
  add/sub/mul, `u256_div_rem` (u64 fast path, u128 fast path, Knuth
  Algorithm D with add-back for full 256-bit division), shifts, bitwise
  ops, `u256_pow_checked`.
- Formatting (`u256_fmt.odin`, `u256_dec.odin`): hex (full and JSON-RPC QUANTITY forms,
  `u256_from_quantity_hex` rejects leading zeros), decimal (chunked
  `10^19` conversion), `parse_units` / `format_units_buf` /
  `format_units` for Wei/Gwei/Ether and arbitrary ERC-20 decimals
  (6, 8, 18, ... up to 77). Fractions longer than `decimals` are
  rejected strictly, even trailing zeros.
- I256 (`i256.odin`): checked add/sub/mul/div_rem/neg, sign-magnitude
  conversions, decimal and big-endian codecs. Division truncates
  toward zero; `I256_MIN / -1` and negating `I256_MIN` are `.Overflow`.
- Address/Hash (`address.odin`): EIP-55 checksummed encode/decode
  (`address_from_hex` validates mixed-case input; `address_from_hex_eip55`
  is the strict variant; `address_is_valid_checksum`), pubkey-to-address.
- Signature (`signature.odin`): validity, EIP-2 low-S normalisation,
  65-byte codec, EIP-155/legacy `v` conversion with overflow checks.
- All fallible/allocating procs are `@(require_results)`.

## Memory / zero-allocation design

Every `*_buf` proc writes into a caller-supplied stack buffer and
allocates nothing (`address_to_checksum_buf`, `hash_to_hex_buf`,
`u256_to_dec_buf`, `format_units_buf`, ...). The allocating wrappers
(`u256_to_dec_string`, `address_to_checksum`, `hash_to_hex`,
`format_units`) take `allocator := context.allocator`, clone the stack
result once, and return `""` on allocation failure. Arithmetic is
fixed-size limb loops over native `u128` — no heap, no division
libraries, no hidden contexts.

## Imports

`onaz:crypto/keccak256`, `core:encoding/endian`, `core:math/bits`, `core:strings` (clone),
`core:testing` (tests only).

## Tests

`odin test chain/evm/types -collection:onaz=.` runs 33 tests: Keccak-256
official vectors (empty, `abc`, `transfer(address,uint256)`), Knuth D
including a constructed add-back trigger, u64/u128 boundary arithmetic,
hex/decimal/unit round-trips, JSON-RPC QUANTITY rules, differential checks
against the pre-optimisation hex/address/U256 codecs, all-256-byte hex decode
rejection at every position of 20/32-byte inputs, I256 MIN/MAX
edges, all 8 EIP-55 spec vectors, EIP-155 mainnet `v` (37/38), and
EIP-2 low-S flipping.

## Credits

Semantics follow RustCrypto's `ruint` and Paradigm's
`alloy-primitives` (MIT / Apache-2.0) — EVM wrapping arithmetic,
QUANTITY hex rules, EIP-55/EIP-155/EIP-2 edge cases — reimplemented
idiomatically in Odin.
