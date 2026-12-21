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

`entry_point` and `chain_id` are caller-supplied trust inputs. They must match
the actual EntryPoint contract and chain before signing/submission; v0.7
hashes them in the outer ABI encoding and v0.8 binds them in the EIP-712
`ERC4337` / `1` domain. `initCode`, `callData` and `paymasterData` are borrowed
for the call only; all outputs are stack values or caller-owned buffers.
