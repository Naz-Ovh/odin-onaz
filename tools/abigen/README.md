# tools/abigen

Build-time Odin code generator for typed Solidity ABI wrappers over
`onaz:chain/evm/abi`. It reads a standard `.abi.json` array (or a
Foundry/Hardhat artifact JSON object containing an `abi` array) and
writes one deterministic Odin source file of constants, structs and
typed encode/decode wrappers.

## Usage

```sh
odin run tools/abigen -collection:onaz=lib -- \
  <in.abi.json> <out.odin> -package:<name> [-prefix:<Name>]
```

- `--version` (or `version`): print `abigen <version>`, taken from the
  repository-root `VERSION` file, and exit without generating code.
- `<in.abi.json>`: Solidity ABI JSON array, or an artifact with `abi`.
- `<out.odin>`: generated output path.
- `-package:<name>`: package clause of the generated file (required).
- `-prefix:<Name>`: optional identifier prefix (for example `Token`)
  applied as `<Name>_` to every generated public type, proc and
  constant, and as lowercase `<name>_abigen_` to private helpers.

Example:

```sh
odin run tools/abigen -collection:onaz=lib -- \
  tools/abigen/testdata/erc20.abi.json tools/abigen/example/erc20_gen.odin \
  -package:main
```

## Generated API

Two tiers are exposed:

- **High level** (`[high]`): per-function `<fn>_encode(args..., allocator)`
  and `<fn>_decode_result(data, allocator)`; per-event `<Event>_decode`
  taking `[]types.Hash` topics and `[]u8` data; per-custom-error
  `<Error>_decode` taking full revert bytes (4-byte selector + data).
- **Low level** (`[low]`): the 4-byte `<FN>_SELECTOR` constants,
  `<EVENT>_TOPIC0` constants, `<ERROR>_SELECTOR` constants and the
  generated tuple structs. Encoders write with `onaz:chain/evm/abi`
  `Word_Writer` procedures and decoders read with `Word_Reader`
  procedures into generated results; private helpers are emitted only
  when a wrapper uses them. Callers can also use the codec package
  directly.

Generated types follow `onaz:chain/evm/abi`:

| Solidity | Odin |
| --- | --- |
| `uintN` | `types.U256` (all bit widths; encoder/decoder enforce the declared width) |
| `intN` | `types.I256` |
| `address` | `types.Address` |
| `bool` | `bool` |
| `bytesN` | `[N]u8` |
| `bytes` | `[]u8` |
| `string` | `string` |
| `T[k]` | `[k]T` |
| `T[]` | `[]T` |
| tuple | generated struct with named fields |

Event inputs that are indexed dynamic values (or indexed static
multi-word values such as `uint256[2]` or tuples) are hashed into a
single topic by the EVM and are surfaced as `[32]u8` topic hashes.

Return values: zero outputs return an empty `<Fn>_Result` struct, one
output returns that value directly, and multiple outputs return a
generated `<Fn>_Result` struct.

### Naming rules

- Function, field and argument identifiers are converted to Odin
  `snake_case`; types are `Ada_Case`. Solidity keywords and Odin
  keywords are avoided by appending `_` or using deterministic
  `arg_<i>` / `field_<i>` / `result_<i>` fallbacks.
- Overloaded functions, events and errors share a name: each overload
  group is ordered by canonical signature (lexicographic, ABI order as
  tiebreaker) and gets `_0`, `_1`, ... suffixes, so `transfer(address,
  uint256)` and a second `transfer` become `transfer_0` and
  `transfer_1`. Single-name entries keep the bare name.
- Generated names are deterministic on repeated runs.

### Example usage

```odin
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

main :: proc() {
	from: types.Address
	to: types.Address
	amount := types.u256_from_u64(123_456_789)
	calldata, err := transfer_encode(to, amount)
	assert(err == .None)
	defer delete(calldata)
	selector: [4]u8
	copy(selector[:], calldata[:4])
	assert(selector == TRANSFER_SELECTOR) // 0xa9059cbb

	word := types.u256_to_be_bytes(types.u256_from_u64(42_000))
	balance, berr := balance_of_decode_result(word[:])
	assert(berr == .None)
	assert(types.u256_eq(balance, types.u256_from_u64(42_000)))

	from_topic: types.Hash
	to_topic: types.Hash
	copy(from_topic[12:], from[:])
	copy(to_topic[12:], to[:])
	topics := [3]types.Hash{TRANSFER_TOPIC0, from_topic, to_topic}
	ev, eerr := Transfer_decode(topics[:], word[:])
	assert(eerr == .None)
	assert(ev.to == to)
}
```

## Files

- `main.odin` - CLI argument parsing, file I/O.
- `gen.odin` - ABI artifact/array loading, descriptor model, naming
  and wrapper orchestration.
- `emit_encode.odin` - direct word-writer encoder generation.
- `emit_decode.odin` - direct word-reader result decoder generation.
- `emit_event.odin` - direct event-log and custom-error decoders.
- `emit_helpers.odin` - destroy helpers and helper reachability.
- `emit_wrappers.odin` - public encode/decode/event/error wrappers and constants.
- `names.odin` - casing, sanitising, keyword and uniqueness helpers.
- `abigen_test.odin` - golden, determinism, artifact, prefix and
  feature tests.
- `testdata/erc20.abi.json`, `erc721.abi.json`, `tricky.abi.json`,
  `static_all.abi.json`, `dynamic_all.abi.json`, `decode_all.abi.json`,
  `events_all.abi.json`, `clash.abi.json` - input fixtures (ERC-20,
  ERC-721 with overloads, nested tuples, arrays, indexed dynamic events
  and custom errors, static/dynamic encoders, result decoders, event and
  error decoders).
- `testdata/*.golden` - expected generated output (kept as `.golden`
  so the gate does not build them as packages).
- `example/main.odin` - runnable high-level and low-level demo.
- `example/erc20_gen.odin` - generated ERC-20 wrapper used by example.

## API summary

Tool (`package main`): `generate_odin(abi_json, package_name, prefix,
allocator) -> (string, abi.Error)`; `main` implements the CLI.

Generated file: `<FN>_SELECTOR`, `<EVENT>_TOPIC0`, `<ERROR>_SELECTOR`,
`<Fn>_Result` / tuple / `<Event>_Event` / `<Error>_Error` structs,
`<fn>_encode`, `<fn>_decode_result`, `<Event>_decode`,
`<Error>_decode`.

## Memory and ownership

Generated `_encode` returns `[]u8` owned by the caller (`delete` with
the same allocator). Generated decode wrappers allocate decoded
`bytes`, `string`, slices and nested structs into the supplied
allocator; callers own those allocations and release them with the
corresponding `delete`/`mem.free` (or use an arena/allocator of the
same lifetime). Validation and offset/decode errors come from
`onaz:chain/evm/abi` (`abi.Error`), plus `.Selector_Mismatch` for
custom-error wrappers whose 4-byte prefix does not match.

## Tests

Run from the repository workdir with the collection flag:

```sh
odin test tools/abigen -collection:onaz=lib \
  -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param \
  -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do \
  -warnings-as-errors -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true

odin check tools/abigen/example -collection:onaz=lib
odin run tools/abigen/example -collection:onaz=lib
```

Tests cover golden generation for ERC-20, ERC-721 and the tricky ABI,
byte-identical determinism, Foundry/Hardhat artifact extraction,
prefix naming and edge features (overloads, nested tuples, fixed and
dynamic arrays, indexed dynamic event fields, custom errors). The
example checks the known `transfer(address,uint256)` selector
`0xa9059cbb`, exact calldata bytes, `balanceOf` decoding and a
`Transfer` log through both the generated wrapper and the low-level
`chain/evm/abi` calls.

## Credits

The generator and its tests are original Odin code written against
the Solidity ABI specification and the existing `onaz:chain/evm/abi`
API. The wrapper shape and overload naming approach are inspired by
alloy-rs `sol!` (MIT / Apache-2.0); no upstream code was copied.
