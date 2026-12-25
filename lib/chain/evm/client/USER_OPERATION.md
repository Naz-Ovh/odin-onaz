# ERC-4337 UserOperation v0.7 / v0.8 helpers

`user_operation.odin` provides allocation-free packing and `getUserOpHash`
calculation for PackedUserOperation v0.7 and v0.8. It only checks wire fields,
hashes and packs data; it does **not** sign, submit, manage nonces, simulate
validation or verify inclusion. Callers must sign and submit explicitly.

References: `eth-infinitism/account-abstraction` tags `v0.7.0` and `v0.8.0`
(`contracts/core/EntryPoint.sol`, `UserOperationLib.sol`, `Eip7702Support.sol`).

## Packing vs pre-submission checks

`user_operation_pack_fields`, `user_operation_hash`,
`user_operation_pack_account_gas_limits` and `user_operation_pack_gas_fees`
follow the wire widths: packed account gas limits, gas fees and paymaster gas
fields are uint128; `preVerificationGas` is uint256. They reject values above
uint128 and reject `maxPriorityFeePerGas > maxFeePerGas`.

Both EntryPoint v0.7 and v0.8 `_validatePrepayment` separately apply AA94:
all seven gas values, including `preVerificationGas`, must be
`<= type(uint120).max`. Call `user_operation_check_aa94` before submission to
apply that stricter execution guard and receive `EntryPoint_AA94_Overflow`.
Wire packing/hash intentionally does not reject uint120-overflowing values.

## Paymaster

`paymaster` is `Maybe(types.Address)`. Use `nil` (absent) for no sponsor;
absent also requires zero paymaster gas limits and empty `paymaster_data`.
Providing `Some(address)` writes the 52-byte prefix (20-byte address,
16-byte verification gas, 16-byte postOp gas) followed by `paymaster_data`.

Both versions conservatively reject `Some(zero address)` with
`Invalid_Paymaster`. This is intentionally stricter than v0.7 EntryPoint,
which unpacks a zero paymaster without AA98; v0.8 adds the explicit AA98
zero-paymaster check. `user_operation_paymaster_and_data_buf` rejects short
destinations and destination aliasing with the operation or borrowed
`paymaster_data` (`.Buffer_Too_Small`, `.Aliasing`) before writing.

## EIP-7702 and trust boundary

v0.8 recognises the `0x7702` initCode marker only when the first 20 bytes are
`0x77 0x02` zero-padded (`Eip7702Support._isEip7702InitCode`). The hash uses
the sender's verified delegate rather than the marker bytes: the caller must
set `eip7702.delegate`, confirm the sender code carries the `0xef0100`
delegation prefix, and set `verified = true`. The helper cannot read chain
state. Hash input is delegate + `initCode[20:]` (or delegate alone when
`initCode.length <= 20`), matching `v0.8.0`. v0.7 rejects marker initCode as
`.Unsupported_7702`.

### Signed authorization

`User_Operation.eip7702_auth` is an optional borrowed pointer to
`Bundler_7702_Authorization` (`bundler_7702.odin`) for the ERC-7769
`eip7702Auth` field. Build that value once per signed authorization with
`bundler_7702_verify_authorization(ctx, signed_authorization, allocator)`: it
checks canonical signature ranges (valid r/s/y parity and low-S), hashes the
EIP-7702 `0x05` RLP preimage through `tx.authorization_recover_authority`, and
returns the signed `tx.Signed_Authorization` by value plus its recovered
authority, or a specific error. It never signs, submits or retries.

The encoder, `user_operation_validate_wire`, `user_operation_hash` and the
bundler client only compare the stored values and never recover keys; the
verifier is not referenced by them, so applications that never verify an
authorization do not link secp256k1. They reject the zero-value verified
struct as
`.Unverified_7702_Authorization`, require a nonzero stored authority equal to
`op.sender` (`.Invalid_7702_Authority`), authorization chain id 0 or equal to
`op.chain_id` (`.Invalid_7702_Chain_Id`), nonce less than `2^64 - 1`
(`.Invalid_7702_Nonce`), valid low-S signature (`.Invalid_7702_Signature`,
`.High_7702_S`), and when the `0x7702` marker is present require the
authorization delegate to equal `eip7702.delegate`
(`.Mismatched_7702_Delegate`). The verifier reports `.Invalid_7702_Context`,
`.Invalid_7702_Signature`, `.High_7702_S` and `.Allocation_Failed`.

The recovered authority is only as trustworthy as the constructor call:
callers must derive `Bundler_7702_Authorization` with
`bundler_7702_verify_authorization` from a trusted secp256k1 context and signed
authorization, never by filling the struct's authority from untrusted input.
v0.7 has no EIP-7702 support: direct hash/validation rejects the marker or
authorization as `.Unsupported_7702`, and bundler requests reject them with
`Bundler_Codec_Error.Unsupported_7702_Authorization`.

`entry_point` and `chain_id` are caller-supplied trust inputs. They must match
the actual EntryPoint contract and chain before signing/submission; v0.7
hashes them in the outer ABI encoding and v0.8 binds them in the EIP-712
`ERC4337` / `1` domain. `initCode`, `callData` and `paymasterData` are borrowed
for the call only; all outputs are stack values or caller-owned buffers.
