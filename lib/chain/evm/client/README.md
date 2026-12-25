# onaz:chain/evm/client

High-level EVM client composing `chain/evm/{rpc,abi,tx,eip712,signer,types}`
for dApps and wallets. It fills, signs and sends transactions; calls
contracts with ABI decoding and revert decoding; exposes ERC-20, ERC-721,
ERC-1155 and Multicall3 helpers; and answers EIP-1193 wallet requests.
Every layer below the one-call helpers is public for callers that need a
faster or more explicit path.

Import it as `import "onaz:chain/evm/client"` with `-collection:onaz=.`.

## Example

```odin
import "core:fmt"
import "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

local, _ := signer.from_hex("ac0974...ff80") // Anvil account #0
s: signer.Signer = local
c := client.client_init(rpc.client_init(mock_transport), s)
defer client.client_destroy(&c)

// High-level: one call for balances, transfers and fills.
bal, err := client.erc20_balance_of(&c, token, owner)
hash, herr := client.erc20_transfer(&c, token, recipient, types.u256_from_u64(1000))

// Lower-level: calldata, rpc, tx and signer building blocks.
data, _ := client.erc20_transfer_calldata(recipient, types.u256_from_u64(1000))
defer delete(data)
t, _ := client.fill_tx(&c, client.Tx_Request{to = token, data = data})
defer tx.tx_destroy(&t)
signed, _ := signer.signer_sign_tx(&s, t)
raw, _ := tx.signed_tx_encode(signed)
defer delete(raw)
h, _ := rpc.send_raw_transaction(&c.rpc, raw)
```

A complete offline runnable program is in `example/main.odin`; it shows
the high-level ERC-20 balance and transfer and then repeats both through
low-level calldata, `rpc`, `signer` and `tx` calls.

## API

### High-level

- `Client{rpc, signer: Maybe(signer.Signer), chain_id, ...}`,
  `client_init(rpc_client, signer := nil)`, `client_destroy(c)`.
  `client_set_approval_hook(c, user, hook)` installs the EIP-1193
  approval callback. The client owns any moved-in signer.
- `fill_tx(c, req, allocator) -> (tx.Tx, Error)` fills absently set chain
  id (cached on the client), pending nonce, fees and gas estimate, never
  overriding caller fields. EIP-1559 fees come from `eth_feeHistory` base
  fee x2 plus `eth_maxPriorityFeePerGas` (with a `feeHistory` reward
  fallback); chains without a base fee fall back to legacy `gas_price`.
- `send_tx(c, req, allocator) -> (types.Hash, Error)` fills, signs with
  the client signer and calls `eth_sendRawTransaction`.
- `wait_for_receipt(c, hash, confirmations := 1, timeout, poll_interval,
  allocator) -> (rpc.Receipt, Error)` blocks the calling thread; the sleep
  between polls is the only wait. A receipt without a block number cannot
  satisfy `confirmations > 1` and keeps polling until timeout; a
  nonpositive `poll_interval` uses the default one-second interval. The
  receipt is caller-owned (`rpc.receipt_destroy`).
- `call_contract(c, to, function, args, block, allocator)` and
  `call_contract(c, to, selector, param_types, args, return_types, block,
  allocator)` return owned `[]abi.Abi_Value` values. Reverts with data are
  decoded through `abi.decode_revert` and returned as `Revert{decoded,
  reason}`.
- `balance`, `nonce`, `chain_id` read helpers (`chain_id` is cached).
- ERC-20: `erc20_name`, `erc20_symbol`, `erc20_decimals`,
  `erc20_total_supply`, `erc20_balance_of`, `erc20_allowance`,
  `erc20_transfer`, `erc20_approve`, `erc20_transfer_from`.
- ERC-721: `erc721_owner_of`, `erc721_balance_of`, `erc721_token_uri`,
  `erc721_safe_transfer_from`.
- ERC-1155: `erc1155_balance_of`, `erc1155_balance_of_batch`,
  `erc1155_uri`, `erc1155_safe_transfer_from`.
- Multicall3: `multicall3_aggregate3(c, calls, block, allocator)` at
  `0xcA11bde05977b3631167028862bE2a173976CA11`.
- EIP-1193: `wallet_handle_request(c, method, params_json, allocator) ->
  (result_json, Error)` handles `eth_chainId`, `eth_accounts`,
  `eth_requestAccounts`, `personal_sign`, opt-in `eth_sign`,
  `eth_signTypedData_v4`, `eth_sendTransaction` and opt-in
  `wallet_switchEthereumChain`; every other `eth_*` method is passed
  through to the RPC transport. This legacy entry point is
  trusted-local mode for in-process callers. Extensions and other
  multi-caller hosts must instead use
  `wallet_handle_request_from(c, caller, method, params_json, allocator)`
  with a host-validated canonical `Wallet_Caller{origin, permissions}`:
  empty origins and nil stores are rejected with 4100, `eth_accounts`
  and every signing/submission method require a grant for that origin
  (`origin_permissions_init`/`_destroy`/`_grant`/`_lookup`/`_revoke` own
  the in-memory store; persistence is the host's job),
  `wallet_switchEthereumChain` requires the switch opt-in, a candidate
  provider and user approval, and passthrough is limited to explicit safe
  reads (`is_safe_read_method` list), never signing or wallet methods.
  The approval hook runs before signing and denial returns code 4001.
  With no hook set (`client_set_approval_hook`), every signing or switch
  request is rejected with 4001: wallets must opt in. `eth_sendTransaction`
  fills the transaction once, shows the approval hook the complete filled
  transaction (`Approval_Request.tx` and `filled_tx`), and verifies the
  signer, origin permission and actual chain are unchanged before
  broadcasting that same filled transaction without refilling. Every
  signing method uses the same post-approval check: the signer must still
  exist with the approved address, the origin grant must still hold, and
  typed data whose domain names `chainId` must still match the live chain;
  then signing uses the fresh signer. `eth_requestAccounts` also rejects
  if the signer rotated while the prompt was open, rather than granting
  or returning the old address.
  `wallet_switchEthereumChain` builds a fresh candidate RPC client through
  `client_set_switch_chain_provider(c, user, hook)`, verifies the
  candidate's actual chain id, and only then swaps it in and updates the
  cache; failures destroy the candidate and preserve the live client.
  `error_code(err)` maps errors to EIP-1193 / EIP-1474 codes including
  4001, 4100, 4200, 4902, -32602 and -32603.

`eth_sign` is refused with 4200 unless `Client.allow_eth_sign` is set;
`wallet_switchEthereumChain` is refused with 4200 unless
`Client.switch_chain_enabled` is set and a switch provider is installed
(optionally constrained by `switch_chain_target`).

### Asynchronous EIP-1193 requests

`Async_Wallet_State` is a sans-I/O per-request state machine for browser
wallets. `async_wallet_start` / `async_wallet_start_local` decode, check and
return the next host action; `async_wallet_start_recovery` additionally binds
the embedded `eth_sendTransaction` state to `async_tx_recovery_*`. Use
`async_wallet_begin` (native `rpc.Async_Session`) or `async_wallet_begin_host`
(browser adapter callback) for a Send action, report the id with
`async_wallet_on_sent`, and deliver replies with `async_wallet_on_reply` or
`async_wallet_on_send_failed`. `Async_Wallet_Request_Table` bounds many
pending requests from several origins in a small handle array; slots are
allocated on begin and freed on done. `async_wallet_table_fail_origin` and
`async_wallet_table_fail_all` take `[]Async_Wallet_Request_Outcome` (id,
Cancelled/Unknown, tx_hash, host request_id); extra active requests stay
active for the next call. `async_wallet_table_destroy` also takes outcomes
and frees the table once empty.

| Action | Host does |
| --- | --- |
| `Send` | Begin it with `target` (`&c.rpc` or switch candidate), send the body, call `async_wallet_on_sent`, then feed `Async_Wallet_Reply` through `async_wallet_on_reply`. |
| `Approve` | Show `async_wallet_approval_view(token)` exactly, then call `async_wallet_approve(token, approved)`. Denial returns 4001 and no signature. |
| `Prepare` | Recovery only: save `record` once by strict CAS, call `async_wallet_recovery_register_save`, then `async_wallet_recovery_arm` with the commit proof; send the returned raw Send once. |
| `Done` | Return `result` to the dapp and delete it with the start allocator. |
| `Cancelled` / `Unknown` | Reject the request; a begun raw send returns `Unknown` with its signed `tx_hash`, and an RPC failure on it also returns the owned error beside the action; never send it again. |

```odin
st: client.Async_Wallet_State
defer client.async_wallet_destroy(&st)
act, err := client.async_wallet_start(&c, &st, caller, "personal_sign", params)
// act.kind == .Send: begin with the browser callback, send, then
// on_sent(act, id); feed the adapter event with async_wallet_on_reply.
// act.kind == .Approve: show view, then one approve call.
if act.kind == client.Async_Wallet_Action_Kind.Approve {
	view, ok := client.async_wallet_approval_view(&st, act.approval_token)
	// show view.message / view.params_json / view.origin to the user
	act, err = client.async_wallet_approve(&c, &st, act.approval_token, approved)
}
// act.kind == .Done: act.result is the JSON reply for the dapp.
```

### Fee calculations

These helpers use integer arithmetic and perform no RPC calls. Prices are
in wei per gas. A basis point is 0.01%, so `1000` means 10%.

- `eip1559_next_base_fee(base, used, limit)` applies the standard post-London
  Ethereum rule. Chains with different fee parameters need their own rule.
- `eip1559_validate_fee_caps(max_fee, tip)` rejects tips above the cap.
  `eip1559_effective_gas_price(base, max_fee, tip)` also rejects a base fee
  above the cap and returns the price payable in that block.
- `fee_replacement_bump_ceil(old, bps)` requires a positive bump and rounds
  up with at least one wei of growth. Apply it separately to each fee cap.
  The receiving node determines whether a replacement is acceptable.
- `gas_limit_with_buffer(estimate, bps)` rounds up. Check the result against
  the block gas limit before use.

Invalid inputs return `Invalid_Params`; unrepresentable results return
`Fee_Overflow`. The helpers do not change transaction fill defaults.

### Wallet events for a single origin

Create one `wallet_events_subscribe` subscription per trusted, canonical
browser origin. Keep the origin string alive and immutable while the
subscription or any returned event refers to it. Each call returns
`(event, emitted, err)`. Check the error first, then deliver only emitted
events to the matching origin.

- Call `wallet_events_connect` after verifying the live chain. After a
  verified switch, use `wallet_events_sync_chain`. Both compare the host's
  observation with the client's committed chain ID.
- Call `wallet_events_sync_accounts` after connection, a grant, a revocation,
  or a signer change. It derives the visible account from the active signer
  and the origin's grant. An absent account on an `Accounts_Changed` event
  means the host should publish `[]`.
- Call `wallet_events_disconnect` on transport loss. Reconnect and sync
  accounts after restoring the connection.

Subscriptions perform no I/O and install no listeners. Provider notifications
can prompt a refresh. They cannot establish a grant or verify the chain.

### Optional recovery for asynchronous broadcasts

Use this flow when a wallet can stop between submitting a transaction and
receiving its hash. The host owns storage and transport. Ordinary `async_tx_*`
flows incur no recovery writes or extra hashing.

1. Load a dedicated revisioned slot. Only an absent slot (revision zero) or
   an empty slot may accept a new attempt. Treat any other contents as
   unresolved, including malformed records. Keep this slot separate from OWAL.
2. Call `async_tx_recovery_init` before `async_tx_start`. Keep the two scratch
   buffers disjoint and stable until `async_tx_recovery_destroy`. Route **all**
   replies through `async_tx_recovery_on_reply`. Handle `.Action` normally,
   including explicit approval of the filled transaction.
3. On `.Prepare`, save the exact record with a strict, durable compare-and-swap
   against the loaded revision. Before the callback runs, register the save
   using `async_tx_recovery_register_save` with the preparation generation,
   storage session, operation ID and expected next revision. Use a distinct
   session per adapter lifetime and never recycle operation IDs within it.
4. Only a trusted storage callback confirming **commit** may supply the
   matching proof to `async_tx_recovery_arm`. Dispatch the returned send
   action once. On storage failure or conflict, stop and reload. Never
   construct a proof from an incoming application or provider message.
5. After interruption, cancellation or an ambiguous response, keep the
   marker. Recheck the endpoint chain and current origin grant before using
   `async_tx_recovery_unknown`. Offer an explicit lookup by hash. A missing
   receipt does not rule out a pending broadcast. Never automatically sign
   or send again.
6. With a verified matching result, call `async_tx_recovery_cleanup` and
   compare-and-swap an empty payload against the marker revision. The write
   advances the revision, preventing stale writers from restoring the marker.
   A conflict requires a reload.

The record contains the signed transaction hash, origin, chain ID, signer
and nonce. These fields are public metadata and may reveal account activity.
Protect access to the slot. The codec checks structure; it cannot authenticate
storage or prove a transaction reached the network. Decoded origins borrow
the input bytes. Copy a browser load result before retaining it past its callback.

### Coordinating nonces across origins

Use one `Nonce_Coordinator` for every origin sharing a signer. Serialize access
in the host and initialize the slot and account arrays once. Keep each borrowed
origin string alive and unchanged until its last slot is released or retired.

1. Verify the chain, restore permissions, and import unresolved recovery records
   with `nonce_coord_import_unknown` before taking new reservations.
2. Pass a fresh pending nonce to `nonce_coord_reserve`. Put the returned nonce
   into the transaction before approval. Keep the reference with that attempt.
3. Use `nonce_coord_release` only if signing and submission never occurred.
   Once signed, bind the exact attempt with `nonce_coord_bind` before dispatch.
   If binding fails, stop dispatch and reconcile the signed attempt.
4. Retire a slot with `nonce_coord_retire` only after independently verifying
   that the finalized account nonce exceeds the reserved nonce. The account
   retains its finalized floor for the coordinator's lifetime.

The coordinator stores no durable state. Size slots for concurrent attempts
and the account array for distinct chain/signer pairs with retained floors.
Capacity exhaustion returns an error and leaves existing reservations intact.

### Recognizing a replacement

Pass a verified canonical block, the candidate transaction and its receipt to
`tx_replacement_observe`. The host must verify the chain and trust the decoded
transaction fields. The helper compares identities and block membership; it
does not reconstruct the transaction hash or verify a block proof.

`Original_Mined` and `Replaced` both include a `reverted` flag. A zero-value
self-send with empty input may suggest cancellation, but cannot establish intent.
Missing or inconsistent evidence gives `Insufficient`. Recheck after a reorg,
and verify finality separately before retiring a nonce. A timeout or a missing
receipt alone cannot establish that the transaction was dropped.

### ERC-4337 bundler requests

`bundler_request_*` encodes and validates the ERC-7769 params array for
`eth_estimateUserOperationGas` and `eth_sendUserOperation`; the typed
`Bundler_Estimate_Query` / `Bundler_Send_Query` paths in `bundler_client.odin`
use these same encoders for sync, async and browser adapter requests. The
encoder only hashes, validates and serializes caller input; it never signs,
retries or resubmits. `Bundler_Entry_Point` and `User_Operation` remain
caller-verified trust inputs.

Field order and lowercase hex bytes match the existing wire shape, with
quantities in canonical `0x` form. An EntryPoint v0.8 `0x7702` padded
`initCode` marker encodes `factory` as `0x7702` and `factoryData` as
`initCode[20:]` (ERC-7769 "Support for EIP-7702 authorizations"; ERC-4337
"Support for EIP-7702 authorizations"). The userOpHash uses the v0.8
`Eip7702Support` delegate override: `keccak256(delegate || initCode[20:])`,
or `keccak256(delegate)` when the marker is at most 20 bytes, never the
marker bytes themselves (account-abstraction tag `v0.8.0`,
`Eip7702Support.sol` `_getEip7702InitCodeHashOverride`; `UserOperationLib.sol`
`PACKED_USEROP_TYPEHASH`). EntryPoint v0.7 has no EIP-7702 support; marker,
`eip7702` option and `eip7702_auth` are rejected with
`Bundler_Codec_Error.Unsupported_7702_Authorization` before encoding.

Set `op.eip7702.delegate` (with `verified = true`) for the hash delegate.
An optional signed EIP-7702 authorization is carried by
`op.eip7702_auth: ^Bundler_7702_Authorization`, a borrowed value built once per
authorization with `bundler_7702_verify_authorization(ctx, signed_auth,
allocator)`. The verifier checks canonical signature ranges (valid r/s/y
parity and low-S), hashes the EIP-7702 `0x05` RLP preimage through
`tx.authorization_recover_authority`, and returns the signed
`tx.Signed_Authorization` by value together with its recovered authority; it
never signs or submits. Only when supplied is the authorization encoded as
`"eip7702Auth":{"chainId":"0x...","address":"0x...","nonce":"0x...","yParity":"0x0|0x1","r":"0x...","s":"0x..."}`,
as canonical quantities in the ERC-7769 object field (ERC-7769
`eth_sendUserOperation` / "Support for EIP-7702 authorizations"; EIP-7702
tuple fields).

The encoder, `user_operation_validate_wire`, `user_operation_hash` and the
bundler client never perform key recovery and do not reference the verifier;
they only compare the stored verified value, so applications that never
verify an authorization do not link secp256k1 through the bundler. A zero-value
`Bundler_7702_Authorization` is rejected as `.Unverified_7702_Authorization`.
Validation requires stored authority nonzero and equal to `op.sender`,
authorization chain id 0 (universal) or equal to `op.chain_id`, nonce less than
`2^64 - 1`, valid low-S canonical signature, and (for the `0x7702` marker)
authorization delegate equal to the delegate used in the hash (EIP-7702
"Behavior" steps 1-3 and EIP-2; ERC-4337 EIP-7702 section). Errors are
`.Invalid_7702_Context`, `.Invalid_7702_Signature`, `.High_7702_S`,
`.Allocation_Failed` from the verifier, and `.Invalid_7702_Authority`,
`.Invalid_7702_Chain_Id`, `.Invalid_7702_Nonce`, `.Mismatched_7702_Delegate`
from stored-value validation. v0.7 rejects marker, `eip7702` and `eip7702_auth`
with `Bundler_Codec_Error.Unsupported_7702_Authorization` before encoding.
Errors leave the destination untouched.

The recovered authority is only as trustworthy as the constructor call:
callers must derive `Bundler_7702_Authorization` with
`bundler_7702_verify_authorization` from a trusted secp256k1 context and
signed authorization, never from untrusted field values. Encoding never
allocates in the encoder for any operation, with or without `eip7702_auth`;
the verifier owns the temporary signing-preimage allocation. `User_Operation.eip7702_auth`,
`signature`, `init_code`, `call_data` and `paymaster_data` are borrowed for
the call only; the destination must not alias them or the operation and
authorization structs (`.Aliasing`).

### Tracking a UserOperation

`Bundler_Tracker` is the sans-I/O `eth_getUserOperationReceipt` state
machine. Drive `tracker_step` with monotonic timestamps, then start one poll
through either path: `tracker_begin_poll` on an `rpc.Async_Session`, or for a
browser adapter `tracker_prepare_poll` for an `Async_Read_Request`, send it
with the adapter's `*_begin_builder`, record the returned id with
`tracker_on_sent`, and release a failed send with `tracker_on_send_failed`.
Completion is `tracker_complete_poll` on a session or borrowed
`tracker_decode_poll` / `tracker_fail_poll` for adapter events. Prepared and
outstanding polls are distinct: a second poll is rejected while either is
active, a failed send consumes no poll and leaves the tracker Pending, and
`max_polls` and the deadline count the same on both paths. Stale ids change
nothing; `tracker_cancel` clears a prepared or outstanding poll.

### Low-level

- `Tx_Request` fields are all `Maybe`: `from`, `to`, `value`, `data`,
  `nonce`, `gas_limit`, `max_fee_per_gas`, `max_priority_fee_per_gas`,
  `gas_price`, `access_list`, `chain_id`, `authorization_list`, `kind`.
  `tx_request_destroy` releases builder/parsed slices.
- `Error`, `Client_Error`, `Eip1193_Error`, `Revert`, `error_destroy`,
  `revert_destroy`, `Approval_Request`, `Wallet_Caller`,
  `Origin_Permissions`, `Origin_Grant`, `origin_permissions_init`,
  `origin_permissions_destroy`, `origin_permissions_grant`,
  `origin_permissions_lookup`, `origin_permissions_revoke`.
- `call_contract_calldata(c, to, calldata, return_types, block, allocator)`
  is the raw `eth_call` plus ABI decode path.
- `call_contract_selector`, `call_contract_function` are the two forms
  behind the `call_contract` proc group.
- ERC-20 calldata builders: `erc20_name_calldata`,
  `erc20_symbol_calldata`, `erc20_decimals_calldata`,
  `erc20_total_supply_calldata`, `erc20_balance_of_calldata`,
  `erc20_allowance_calldata`, `erc20_transfer_calldata`,
  `erc20_approve_calldata`, `erc20_transfer_from_calldata`;
  request builders `erc20_transfer_request`, `erc20_approve_request`,
  `erc20_transfer_from_request`; log topics/filters/decoders
  `erc20_transfer_topic`, `erc20_approval_topic`,
  `erc20_transfer_filter`, `erc20_approval_filter`, `log_filter_destroy`,
  `erc20_decode_transfer_log`, `erc20_decode_approval_log` and the
  `ERC20_Transfer` / `ERC20_Approval` structs.
- ERC-721 calldata builders and decoders:
  `erc721_owner_of_calldata`, `erc721_balance_of_calldata`,
  `erc721_token_uri_calldata`, `erc721_safe_transfer_from_calldata`,
  `erc721_decode_owner_of`, `erc721_decode_balance_of`,
  `erc721_decode_token_uri`, `erc721_safe_transfer_from_request`.
- ERC-1155 calldata builders and decoders:
  `erc1155_balance_of_calldata`, `erc1155_balance_of_batch_calldata`,
  `erc1155_uri_calldata`, `erc1155_safe_transfer_from_calldata`,
  `erc1155_decode_balance_of`, `erc1155_decode_balance_of_batch`,
  `erc1155_decode_uri`, `erc1155_safe_transfer_from_request`.
- Multicall3: `MULTICALL3_ADDRESS`, `Multicall3_Call`,
  `Multicall3_Result`, `multicall3_aggregate3_calldata`,
  `multicall3_decode_aggregate3`, `multicall3_destroy_results`.

## Memory and errors

All allocating/fallible procs are `@(require_results)`. `fill_tx` clones
caller `data`, `access_list` and `authorization_list` into the returned
`tx.Tx`, so release it with `tx.tx_destroy`. Encoded calldata, call
results, decoded `[]abi.Abi_Value`, receipt logs and JSON result strings
are caller-owned; destroy them with the matching package destroy proc or
`delete(result, allocator)`. Call `error_destroy(&err, allocator)` on
errors that may hold an `Rpc_Error` or `Revert`. Signer secrets are wiped
by `client_destroy` and are never logged or included in errors.

Host integration (`Receipt_Tracker`): the host owns receipts and transport,
maps each `Request_Receipt` or `Request_Head` action to its own transport
request by `request_id`, and cancels or abandons superseded transport work
when that id becomes stale (reorg or missing-receipt invalidation, a pushed
head superseding a head poll, cancel, or timeout); late completions must be
ignored. Browser adapters use it directly: begin the adapter request for each
request action and echo that tracker `request_id` in `Receipt_Event` /
`Head_Event`; no `Async_Session` is required. Transport/RPC errors have
no dedicated event: report a missing receipt to follow the retry policy,
call `receipt_tracker_cancel` to stop, or let the deadline expire. Arm one timer for `wait_until_ms` from each
request or wait action and call `receipt_tracker_on_tick` at that monotonic
timestamp; request actions wait until the global deadline, and Push mode
has no periodic receipt retry timer while missing (one request per fresh
pushed head). Timestamps must be monotonic (`now_ms` is clamped forward);
events at or after `deadline_ms` time out. Limitations: one transaction per
tracker, single-threaded with no action queue, allocation or persistence;
confirmations are height-based and recheck detects reorgs only from observed
receipt and head events, not finality or full chain state; the host must
validate chain identity, receipt snapshots and transport cancellation
semantics.

## Files

| File | Purpose |
| --- | --- |
| `client.odin` | Client lifecycle, Tx_Request, Error/Revert, reads, contract calls |
| `transactions.odin` | fill_tx, fee/nonce/gas resolution, send_tx, wait_for_receipt |
| `eip1193.odin` | Router entry, error codes and approval check |
| `eip1193_json.odin` | JSON param parsing, formatting and tx request parsing |
| `eip1193_methods.odin` | Wallet method handlers and eth_* pass-through |
| `eip1193_permissions.odin` | Origin-bound account grants and safe-read passthrough list |
| `erc20.odin` | ERC-20 reads, calldata/request builders, log filters/decoders |
| `erc721.odin` | ERC-721 reads, calldata builders/decoders, transfer helpers |
| `erc1155.odin` | ERC-1155 reads, calldata builders/decoders, transfer helpers |
| `multicall3.odin` | Multicall3 aggregate3 encode/decode and call |
| `client_test.odin` | fill/send/receipt/revert offline tests |
| `tokens_test.odin` | ERC-20 known bytes, high-level read, Multicall3 tests |
| `eip1193_test.odin` | personal_sign, typed-data Mail, pass-through, opt-in |
| `eip1193_permissions_test.odin` | Origin grants, isolation, revocation, rotation, invalid callers |
| `example/main.odin` | Runnable high-level and low-level example |

## Tests

```
odin check chain/evm/client -collection:onaz=. -no-entry-point -vet ...
odin test chain/evm/client -collection:onaz=. -vet ... -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
odin run chain/evm/client/example -collection:onaz=.
```

All tests run offline with recorded JSON responses through
`rpc.Mock_Transport` (with tiny recording/sequencing wrappers around a
mock for raw-tx capture and poll count). They cover EIP-1559 and legacy
`fill_tx` with caller fields kept, `send_tx` sender recovery as Anvil #0,
receipt after N polls and timeout, `Error(string)` and custom revert
decoding, ERC-20 calldata known bytes (`0xa9059cbb`), Multicall3 `aggregate3` encode/decode, and EIP-1193 `personal_sign`
approve/deny (4001), `eth_signTypedData_v4` Mail, unknown method (4200),
`eth_sign` opt-in refusal and `eth_blockNumber` pass-through, plus
origin-mode grant/deny, per-origin isolation, revocation, signer
rotation, invalid callers (4100), safe-read-only passthrough and
origin-mode switch refusal, with zero
leaks including error paths.

## Credits

Semantics and API shape follow [alloy](https://github.com/alloy-rs/alloy)
(TX fillers, Provider builder, `sol!` call ergonomics; MIT OR Apache-2.0),
EIP-1193, EIP-1474, ERC-20, ERC-721, ERC-1155 and Multicall3
specifications. Test vectors use the EIP-712 Mail example and Anvil
account #0. This is an original Odin implementation against those public
specs and sibling onaz packages; no upstream code is copied.
