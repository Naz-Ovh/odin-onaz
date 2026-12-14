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
- `verify_with_client(c, msg_text, signature, now, opts, allocator =
  context.allocator) -> Error` runs the same parse, option and time
  checks, then asks `eth_getCode(msg.address)`. If the address has code
  it verifies the 65-byte `r||s||v` signature through EIP-1271
  `isValidSignature(bytes32,bytes)` on that contract, accepting only the
  magic value `0x1626ba7e`; with no code it takes the EOA recovery path
  unchanged. RPC failures return `.Rpc_Error`, a wrong/short contract
  return returns `.Invalid_Signature`.
- `sign(signer, msg, allocator = context.allocator) -> (types.Signature,
  Error)` formats `msg` and signs it through
  `onaz:chain/evm/signer`'s `signer_sign_message`.
- `generate_nonce(allocator = context.allocator) -> (string, Error)`
  returns a fresh 32-character lowercase hexadecimal nonce (16 random
  bytes from `core:crypto`), satisfying EIP-4361's at-least-8
  alphanumeric requirement.

Verification order (shared claims path): 1) strict parse, 2) option
bindings (`domain`, `nonce`, `scheme`, `chain_id`, `address`), 3) time
window (`expiration_time`, `not_before`), 4) signature: EOA EIP-191
recovery, or EIP-1271 when the message address has code. This matches
the `siwe` reference crate, which validates claims and time before EOA
recovery and EIP-1271 fallback. ERC-6492 counterfactual wallets are not
supported (the high-level API takes a fixed `types.Signature` with no
factory-calldata wrapper); deploy the wallet first or call the
low-level EIP-1271 proc.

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
  only on the magic value `0x1626ba7e` (accepting the standard 32-byte
  ABI word or a 4-byte return).
- `EIP1271_MAGIC_VALUE` is the 4-byte magic value `0x1626ba7e`.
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
| `siwe_test.odin` | Spec round-trip, parse errors, verification failure cases, Anvil #0 sign/verify. |
| `eip1271_test.odin` | Mocked-RPC EIP-1271 magic/wrong-return tests and the unchanged EOA path. |
| `example/main.odin` | Offline high-level sign/verify (EOA and mocked EIP-1271) and low-level demo. |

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
error, claim checks before RPC, EOA path with empty code), and nonce
generation, at zero memory leaks.

## Credits

Message format, ABNF grammar and example vectors follow
[ERC-4361](https://eips.ethereum.org/EIPS/eip-4361) (CC0). Parsing and
verification edge cases were informed by the `siwe` / `siwe-parser`
packages (Spruce Systems, MIT OR Apache-2.0).
