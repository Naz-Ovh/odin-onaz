# onaz:chain/evm/abi

Pure-Odin Solidity ABI codec: type parsing and canonicalisation,
standard head/tail encoding and strict decoding, abi.encodePacked,
function selectors and event topics, event-log and revert decoding,
and standard Solidity JSON ABI (.abi.json) parsing. There are no C
dependencies; the package is WASM-safe and follows the Solidity ABI
specification (including the canonical examples for bar, baz, sam
and f(uint256,uint32[],bytes10,bytes)).

## Files

- abi.odin - error enum, the Abi_Type / Abi_Value unions, and the
  Contract_Abi / Decoded_Revert data model.
- type.odin - parse_type, type_canonical, type_is_dynamic,
  type_head_words, selectors/topics, canonical signatures, and the
  type/value destroy helpers.
- encode.odin - validation, encode_params and encode_call.
- encode_writer.odin - checked sizing and direct head/tail writes.
- encode_packed.odin - packed encoding and its caller-buffer variant.
- decode.odin - decode_params, decode_call (strict).
- events.odin - decode_revert, decode_event_log.
- json_abi.odin - parse_json_abi, find helpers, contract_abi_destroy.
- abi_test.odin, abi_decode_test.odin, abi_events_test.odin,
  abi_json_test.odin - specification vectors, adversarial decoding,
  revert/event, and JSON ABI tests.

## API summary

Types and selectors: parse_type (aliases uint/int, nested arrays
and tuples, MAX_DEPTH), type_canonical, type_is_dynamic,
type_head_words, function_selector, event_topic,
function_canonical_sig / function_selector_from_abi,
event_canonical_sig / event_topic_from_abi.

Encoding: encode_params validates variant matches and bit-width /
length ranges and applies exact head/tail offsets (relative to the
enclosing tuple, or to just after a dynamic array length word).
encode_call prepends the 4-byte selector. encode_packed implements
abi.encodePacked: exact scalar widths, raw bytes/string, array
elements padded to 32 bytes; tuples and nested arrays are rejected
as in Solidity.

Decoding: decode_params / decode_call are strict - dynamic offsets
must be 32-byte aligned, in range, and not point into the head;
lengths are bounds-checked before allocation; padding is fully
checked (address top 12 bytes, bool form, uintN unused bits, intN
sign extension, bytesN trailing bytes, and bytes/string tails
including their zero padding). A zero-length fixed array is static
with a zero-word head. decode_event_log verifies topic0 (unless
anonymous), decodes static indexed params from topics, returns the
raw topic as a 32-byte Val_Fixed_Bytes for dynamic indexed params,
decodes the rest from data, and preserves parameter order.
decode_revert handles empty data, Error(string), Panic(uint256)
and custom errors.

JSON: parse_json_abi reads the standard solc/Foundry array format
(function, event, error, constructor; fallback/receive are
skipped), including nested tuple components and tuple[] /
tuple[k] suffixes, indexed flags and stateMutability.

Code generation: for a known contract ABI, `tools/abigen` reads a
standard `.abi.json` (or a Foundry/Hardhat artifact with an `abi`
array) and writes typed Odin constants, structs and encode/decode
wrappers over this package; see `tools/abigen/README.md`.

## Memory and ownership

Everything allocating takes an explicit allocator parameter
(default context.allocator) and fallible/allocating procs are marked
@(require_results).

- `encode_params_buf`, `encode_call_buf` and `encode_packed_buf` return
  a borrowed prefix of `dst`. Never delete it. Keep inputs separate from
  `dst` and consume the result before reusing the buffer. A short buffer
  returns `Buffer_Too_Small` without modifying `dst`.
- Release allocated results from `encode_params`, `encode_call`,
  `encode_packed` and canonical strings with `delete(result, allocator)`.
- parse_type results own nested allocations: release with
  type_destroy(&value, allocator). type_destroy frees the contents
  reachable through the value but not the top-level slot itself.
- decode_params / decode_event_log results own their slices and
  nested values: release with values_destroy, which also frees the
  top-level slice. value_destroy frees one value in place.
- decode_revert payloads: decoded_revert_destroy.
  parse_json_abi results: contract_abi_destroy.
- Destroy procs assume allocator-owned memory. Do not pass
  string/bytes literals or caller/stack-backed slices to them -
  hand-built encode inputs are borrowed and must be kept alive by
  the caller only for the call.
- Every error path frees partial allocations; the test suite runs
  with -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true and reports zero
  leaks, including all adversarial decode cases.
- Selector lookup and index build write canonical signatures into the
  caller-supplied scratch slice. Scratch must not overlap the definitions
  or entries slices, or anything they reference (names, parameter slices,
  nested tuple types). Overlap with the slice storage itself is reported
  as Aliasing; overlap with referenced memory is caller misuse and is not
  detected, avoiding a deep walk on the lookup hot path.

## Imports

Only core:strings, core:encoding/json and the sibling
onaz:chain/evm/types package (U256, I256, Address, Hash and
keccak256). crypto/secp256k1 is deliberately not imported.

## Tests

Run from the packages/onaz directory (collection onaz=.):

    odin test chain/evm/abi -collection:onaz=.
    odin check chain/evm/abi -collection:onaz=. -no-entry-point

Coverage includes the official Solidity ABI spec byte vectors,
ERC-20 transfer calldata and the Transfer event topic, signed
range edges, packed-mode vectors from the Solidity docs, nested
dynamic tuples inside dynamic arrays, revert decoding, nested
tuple[] JSON ABIs, and adversarial offset/length/padding cases.

## Credits

Semantics follow the Solidity ABI Specification and the behaviour
of alloy-dyn-abi and alloy-json-abi (MIT / Apache-2.0). This is an
original pure-Odin implementation written against those
specifications; no upstream code is copied.
