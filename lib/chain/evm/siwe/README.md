# onaz:chain/evm/siwe

EIP-4361 Sign-In with Ethereum for Odin: a `Message` struct with every
EIP-4361 field, a strict ABNF parser and byte-exact formatter, EIP-191
signature verification backed by `onaz:chain/evm/eip712` and
`onaz:crypto/secp256k1`, signing through `onaz:chain/evm/signer`, and
secure nonce generation.

Import it as `import "onaz:chain/evm/siwe"` with `-collection:onaz=.`.

## Example

```odin
import "core:time"
import siwe "onaz:chain/evm/siwe"

msg, err := siwe.parse(text, context.allocator)
defer siwe.message_destroy(&msg, context.allocator)
formatted, ferr := siwe.format(msg, context.allocator)

sig, serr := siwe.sign(&signer, msg, context.allocator)
verr := siwe.verify(text, sig, time.now(), siwe.Verify_Options{
	domain = "example.com",
	nonce  = "32891756",
}, context.allocator)
```

A complete offline runnable program is in `example/main.odin`
(`odin run chain/evm/siwe/example -collection:onaz=.`). It formats a
message, signs it with Anvil account #0, verifies it high-level, then
repeats byte-exact formatting and signature recovery through the
low-level procs.

## API

### High-level

- `verify(msg_text, signature, now, opts, allocator = context.allocator)
  -> Error` strictly parses `msg_text`, checks `opts.domain`,
  `opts.nonce`, `opts.scheme`, optional `opts.chain_id`/`opts.address`,
  enforces `expiration_time` (now >= expiry is `.Expired`) and
  `not_before` (now < not-before is `.Not_Yet_Valid`), and verifies the
  EIP-191 `personal_sign` signature by secp256k1 recovery against the
  message address. Times are compared at whole-second resolution. It is
  the EOA-only path.
- `verify_with_client(c, msg_text, signature: []u8, now, opts,
  allocator = context.allocator) -> Error` runs the same parse, option
  and time checks, then resolves the signature in ERC-6492 order:
  1. if `signature` ends with the ERC-6492 magic suffix, verifies it
     through the universal validator deployless `eth_call` (no `to`;
     `data` is the validator creation bytecode plus `abi.encode(address
     signer, bytes32 hash, bytes signature)`), accepting only a `0x01`
     return;
  2. otherwise asks `eth_getCode(msg.address)`. If the address has code,
     it verifies the raw signature bytes through EIP-1271
     `isValidSignature(bytes32,bytes)` on that contract, accepting only
     the exact canonical 32-byte return `0x1626ba7e` followed by zero
     padding; a wrong magic word returns `.Invalid_Signature`, while a
     malformed length or nonzero padding returns `.Malformed_Response`;
  3. with no code it decodes the 65-byte `r||s||v` signature and takes
     the EOA recovery path.
  RPC failures return `.Rpc_Error`, a wrong/short contract or validator
  return, or a malformed wrapper, returns `.Invalid_Signature`.
- `verify_with_client_signature(c, msg_text, signature: types.Signature,
  now, opts, allocator = context.allocator) -> Error` is a thin wrapper
  that serializes a parsed `types.Signature` as 65-byte legacy `r||s||v`
  (`v` = 27/28) and delegates to `verify_with_client`.
- `sign(signer, msg, allocator = context.allocator) -> (types.Signature,
  Error)` formats `msg` and signs it through
  `onaz:chain/evm/signer`'s `signer_sign_message`.
- `generate_nonce(allocator = context.allocator) -> (string, Error)`
  returns a fresh 32-character lowercase hexadecimal nonce (16 random
  bytes from `core:crypto`), satisfying EIP-4361's at-least-8
  alphanumeric requirement.

Verification order (shared claims path): 1) strict parse, 2) option
bindings (`domain`, `nonce`, `scheme`, `chain_id`, `address`), 3) time
window (`expiration_time`, `not_before`), 4) signature: ERC-6492
validator when the magic suffix is present, else EIP-1271 when the
message address has code, else EOA EIP-191 recovery. This matches the
`siwe` reference crate (claims and time before EOA recovery and EIP-1271
fallback) and ERC-6492's required ordering (suffix check before both
EIP-1271 and ecrecover).

### Low-level

- `Message` fields: `scheme`, `domain`, `address` (`types.Address`),
  `statement`, `uri`, `version`, `chain_id`, `nonce`, `issued_at`,
  `expiration_time`, `not_before`, `request_id`, `resources`.
  Optional fields use `Maybe` so absent and present-empty values remain
  distinct.
- `parse(text, allocator = context.allocator) -> (Message, Error)` is a
  strict EIP-4361 ABNF parser: exact header/title lines, EIP-55
  checksummed `0x` address, RFC 3986 scheme/authority/URI validation,
  version exactly `1`, canonical decimal EIP-155 chain id, nonce >= 8
  ASCII alphanumeric characters, strict RFC 3339 date-times with
  fractional seconds and offsets, RFC 3986 `pchar` request IDs,
  resource URIs, and no trailing data. Returned strings are allocator
  owned.
- `format(msg, allocator = context.allocator) -> (string, Error)`
  validates every field and emits byte-exact EIP-4361 text (no trailing
  newline).
- `message_destroy(msg, allocator = context.allocator)` releases all
  owned strings and the resources slice.
- `signing_hash(msg_text) -> types.Hash` exposes the EIP-191
  `personal_sign` hash; `recover_address(msg_text, signature) ->
  (types.Address, Error)` recovers the EOA address directly.
- `verify_eip1271(c, address, hash, signature, allocator =
  context.allocator) -> Error` is the raw EIP-1271 building block: it
  ABI-encodes `isValidSignature(bytes32,bytes)` for `hash` and the raw
  `signature` bytes, calls `eth_call` on `address`, and returns `.None`
  only on the exact canonical 32-byte return (magic value `0x1626ba7e`
  with zero padding). A wrong canonical magic word returns
  `.Invalid_Signature`; a wrong length or nonzero padding returns
  `.Malformed_Response`; RPC failures return `.Rpc_Error`.
- `EIP1271_MAGIC_VALUE` is the 4-byte magic value `0x1626ba7e`.
- `EIP1271_Result_Status` and `eip1271_decode_result_bytes(raw)` are the
  shared zero-allocation strict decoder used by sync and async EIP-1271
  paths.
- `ERC6492_MAGIC_SUFFIX` is the 32-byte ERC-6492 suffix (`0x6492`
  repeated 16 times).
- `is_erc6492_signature(sig) -> bool` reports whether `sig` ends with the
  ERC-6492 magic suffix.
- `unwrap_erc6492(sig, allocator = context.allocator) -> (factory:
  types.Address, calldata: []u8, inner_sig: []u8, Error)` splits a
  wrapped signature using the strict ABI decoder; malformed offsets,
  lengths and padding return `.Invalid_Signature`. `calldata` and
  `inner_sig` are caller-owned.
- `verify_erc6492(c, address, hash, sig, allocator = context.allocator)
  -> Error` validates the wrapper locally, then calls the universal
  validator with no `to` address and returns `.None` only when the call
  returns `0x01`.
- `ERC6492_VALIDATOR_BYTECODE_HEX` is the viem-sourced creation bytecode
  of the ERC-6492 universal validator used by `verify_erc6492`.
- `Verify_Options{domain, nonce, scheme, chain_id, address}`: empty
  domain/nonce/scheme skip that check; `Maybe` fields are checked only
  when present.

## Files

| File | Purpose |
| --- | --- |
| `siwe.odin` | `Error`, `Message`, `Verify_Options`, ownership cleanup helpers. |
| `validate.odin` | RFC 3986/ABNF validators and strict RFC 3339 date-time parser. |
| `parse.odin` | Strict EIP-4361 message parser. |
| `format.odin` | Message validation and byte-exact formatter. |
| `verify.odin` | Shared claim/time checks, EIP-191 recovery verification, `sign`, `generate_nonce`. |
| `eip1271.odin` | EIP-1271 contract-wallet verification and `verify_with_client`. |
| `erc6492.odin` | ERC-6492 suffix detection, unwrap, deployless validator `eth_call`, and validator bytecode. |
| `siwe_test.odin` | Spec round-trip, parse errors, verification failure cases, Anvil #0 sign/verify. |
| `eip1271_test.odin` | Mocked-RPC EIP-1271 magic/wrong-return tests and the unchanged EOA path. |
| `erc6492_test.odin` | Suffix detection, unwrap round-trip, malformed wrappers, mocked validator 0x01/0x00 and request-shape tests. |
| `example/main.odin` | Offline high-level sign/verify (EOA, mocked EIP-1271 and ERC-6492) and low-level demo. |

## Tests

`odin test chain/evm/siwe -collection:onaz=. -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`

Covers the EIP-4361 / ERC-4361 specification example parsing and byte
for byte round-trip (including implicit scheme, explicit scheme and
explicit port variants), optional fields and empty-vs-absent statement,
parse errors (bad EIP-55 checksum, version, chain id, nonce, URI,
statement, date-time, resource, trailing data), expired and not-yet-valid
messages, wrong domain/nonce/scheme/chain/address options, tampered
signature and tampered message, Anvil account #0 sign -> verify,
mocked-RPC EIP-1271 contract signature (magic value ok, wrong return
error, claim checks before RPC, EOA path with empty code), ERC-6492
suffix detection, ABI unwrap round-trip, malformed offsets/lengths
rejected without panic or RPC, mocked validator `0x01`/`0x00` results,
the validator `eth_call` carrying no `to` address and embedding the
bytecode, and nonce generation, at zero memory leaks.

## Credits

Message format, ABNF grammar and example vectors follow
[ERC-4361](https://eips.ethereum.org/EIPS/eip-4361) (CC0). Parsing and
verification edge cases were informed by the `siwe` / `siwe-parser`
packages (Spruce Systems, MIT OR Apache-2.0).

ERC-6492 follows [ERC-6492](https://eips.ethereum.org/EIPS/eip-6492)
(CC0, now maintained in
[ethereum/ercs](https://github.com/ethereum/ercs/blob/master/ERCS/erc-6492.md)).
The universal validator creation bytecode is from
[wevm/viem](https://github.com/wevm/viem/blob/059cea954c75a129ba24d032759e46f95b5b070f/src/constants/contracts.ts)
`erc6492SignatureValidatorByteCode` (MIT, main commit `059cea9`, viem
2.58.13), cross-checked against
[AmbireTech/signature-validator](https://github.com/AmbireTech/signature-validator/blob/6c57f4a8029521c1b5163f0f79c647a835193398/index.ts)
1.5.0 `universalValidator` (MIT, commit `6c57f4a`). The two copies are
not byte-for-byte identical (different solc codegen outputs); this
package embeds viem's copy.
