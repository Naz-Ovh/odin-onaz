# onaz:chain/evm/eip712

Pure-Odin EIP-191 and EIP-712 typed structured data hashing for Odin:
`personal_sign` and validator-data hashes, EIP-712 `encodeType` /
`typeHash` / `hashStruct` / `domainSeparator` / signing hash, and a
full MetaMask `eth_signTypedData_v4` JSON parser. Zero C dependencies
and no `crypto/secp256k1` import, so the package is WASM-safe. The
only sibling import is `onaz:chain/evm/types` (`U256`/`I256`/
`Address`/`Hash`, `keccak256`), plus `core:` packages.

Import it as `import "onaz:chain/evm/eip712"` with
`-collection:onaz=.`.

## Example

```odin
import "onaz:chain/evm/eip712"
import types "onaz:chain/evm/types"

td, err := eip712.parse_typed_data_json(payload)
defer eip712.typed_data_destroy(&td)
hash, herr := eip712.typed_data_signing_hash(td)

signed := eip712.personal_sign_hash(transmute([]u8)string("hello"))
validator := eip712.eip191_validator_hash(addr, data)
```

## API

- EIP-191 (`eip191.odin`): `personal_sign_hash(message)` and
  `eip191_validator_hash(validator, data)`. Both are zero-allocation
  (`types.keccak256_multi` over stack buffers and caller slices).
- Type encoding (`eip712.odin`): `encode_type(defs, primary)`,
  `type_hash(defs, primary)`, and the destroy helpers
  `value_destroy` / `typed_data_destroy`. Dependencies are discovered
  transitively through arrays (`Person[2][]` -> `Person`), deduplicated,
  and appended sorted by struct name in ASCII byte order; declared
  field type strings are preserved verbatim. Recursive type references
  terminate through the visited set.
- Encoding (`encode.odin`): `hash_struct`, `domain_separator` (only
  set `Domain` fields, canonical order name, version, chainId,
  verifyingContract, salt), `signing_hash_with_domain`, and
  `typed_data_signing_hash`. The domain is hashed with the
  `EIP712Domain` definition from `td.types` (required,
  `.Unknown_Type` when absent); a primary type of `EIP712Domain`
  hashes as `keccak256(0x19 || 0x01 || domainHash)`.
- JSON (`json.odin`): `parse_typed_data_json` for the
  `{types, primaryType, domain, message}` payload. `uintN` accepts a
  JSON integer, a decimal string, or a `0x` hex string; `intN` also
  accepts signed forms; `address` takes an EIP-55 hex string; `bool`
  a JSON boolean; `bytes`/`bytesN` a `0x` hex string (exact length
  checked for `bytesN`); `string` a JSON string. Fractional JSON
  numbers are `.Type_Mismatch`; missing struct fields are
  `.Missing_Field`; nesting past `MAX_DEPTH` (32) is
  `.Max_Depth_Exceeded`.

Error mapping choices (documented because the EIP does not fix
codes): wrong fixed-array / `bytesN` length and JSON kind mismatches
are `.Type_Mismatch`; values outside the declared bit width
(including negative values for `uintN`) are `.Out_Of_Range`; a struct
type repeated along a direct field chain is `.Cyclic_Type` (recursion
through arrays, which can terminate with an empty array, is allowed).
Primitive widths must use canonical Solidity spellings: leading-zero
forms such as `uint08`, `int08` and `bytes01` are `.Invalid_Type`.
Dependency collection (`encode_type`) indexes struct names once, and
top-level hashing caches each struct type's typeHash for that call, so
large schemas and struct arrays avoid repeated linear scans. Small
schemas use an allocation-free linear index.

## Memory / ownership

- `encode_type` returns a caller-owned string: `delete(s, allocator)`.
- `parse_typed_data_json` returns a `Typed_Data` whose strings and
  slices are all allocator-owned; release with `typed_data_destroy`
  (same allocator). The parsed JSON tree is destroyed internally.
- `value_destroy` / `typed_data_destroy` assume allocator-owned
  memory in the style of `onaz:chain/evm/abi`: never pass
  literal-backed strings or slices to them. Hand-built `Value` trees
  borrowing literals are only borrowed by `hash_struct`.
- `hash_struct` allocates only short-lived concatenation buffers with
  the supplied allocator and frees them on every path, including
  errors; tests run with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`
  at 0 leaks.

## Imports

`core:encoding/json` (parser only), `core:strings`,
`onaz:chain/evm/types`, and `core:testing` (tests only).

## Tests

`odin test chain/evm/eip712 -collection:onaz=. -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`

Covers the official EIP-712 `Mail`/`Person` vectors (encodeType,
domainSeparator `0xf2cee3...`, hashStruct `0xc52c0e...`, signing hash
`0xbe609a...`), the same payload via JSON with `chainId` as number,
decimal string, and hex string, EIP-2612-style `Permit` with domain
salt, arrays of structs / fixed and nested arrays, `bytes`/`bytes32`/
negative `int256`/`bool`, three-struct alphabetical dependency
ordering, recursive types, and adversarial error paths (unknown
types, missing fields, wrong fixed lengths, out-of-range
`uint8`/`int8`, invalid hex, malformed JSON, depth overflow, float in
a `uint256` field) with 0 leaks.

Note: `0xd9eba16e...` is the `personal_sign` hash of `"hello world"`
(11 bytes); `"Hello, world!"` hashes to `0xb453bd4e...`. Both are
asserted in the tests.

## Credits

Semantics follow EIP-191, EIP-712, and Paradigm's `alloy-dyn-abi`
EIP-712 implementation (MIT / Apache-2.0), reimplemented idiomatically
in pure Odin.