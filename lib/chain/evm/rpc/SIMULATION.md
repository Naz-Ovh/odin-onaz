# Opt-in `eth_call` simulation overrides

`onaz:chain/evm/rpc` keeps the existing `call` and generic `async_begin` APIs
unchanged. The opt-in wrappers in `simulate_call.odin` expose the checked
`Eth_Call_Params` builder from `simulation.odin` through both a synchronous
`Client` call and an `Async_Session` begin/complete pair.

## API

```odin
import "core:fmt"
import rpc "onaz:chain/evm/rpc"

// Synchronous native path.
bytes, err := rpc.simulate_call(&client, params)
if err != nil {
    rpc.error_destroy(&err)
    return
}
defer delete(bytes)

// Async-session path.
id, request, begin_err := rpc.simulate_call_begin(&session, params)
if begin_err != nil {
    rpc.error_destroy(&begin_err)
    return
}
// The host sends request, then deletes it with the same allocator.
defer delete(request)

bytes, err = rpc.simulate_call_complete(&session, id, response_text)
if err != nil {
    rpc.error_destroy(&err)
    return
}
defer delete(bytes)
```

- `simulate_call(c, params, allocator) -> ([]u8, Error)` validates and writes
  one `eth_call` request through `eth_call_params_write`, sends it on `c`,
  checks the response envelope/id, and returns the decoded Solidity return
  bytes. Validation or request-build failure leaves `Client.next_id` unchanged.
  A transport failure advances the id as with the existing typed client calls.
- `simulate_call_begin(s, params, allocator) -> (u64, []u8, Error)` builds one
  owned `eth_call` request with the candidate session id embedded, then commits
  the id and pending slot only after construction succeeds. It follows
  `Async_Session` capacity, zero-session storage and monotonic-id semantics.
- `simulate_call_complete(s, id, response, allocator) -> ([]u8, Error)`
  consumes the pending id through `async_complete`, then decodes the raw result
  into owned return bytes. `async_cancel` and `async_fail` work unchanged on ids
  issued by `simulate_call_begin`.

## Wire format and validation

Both paths use the same private checked sizing/write helpers behind
`eth_call_params_write`; there is no second serializer. The JSON-RPC method is
`eth_call`, with params exactly:

`[call_object, block_tag, state_overrides?, block_overrides?]`

The call object matches `param_call_object`. State overrides use Geth keys
`balance`, `nonce`, `code`, `state`, `stateDiff`,
`movePrecompileToAddress`; block overrides use `number`, `prevRandao`, `time`,
`gasLimit`, `feeRecipient`, `baseFeePerGas`, `blobBaseFee`. `Maybe` preserves
absent versus explicit empty, and `null` is inserted before block overrides
when state overrides are absent. See `simulation.odin` for the field limits.

`simulate_call`/`simulate_call_begin` contract validation before any RPC:

| `Simulation_Error` | Returned `Error` |
| --- | --- |
| `Invalid_Fee_Fields`, `Invalid_Block` | `Decode_Error.Invalid_Quantity` |
| `Invalid_Builder`, `State_And_State_Diff`, `Duplicate_Account`, `Duplicate_Slot` | `Decode_Error.Wrong_Type` |
| `Overflow` | `Decode_Error.Overflow` |
| `Allocation_Failed` | `Decode_Error.Allocation_Failed` |

Call `eth_call_params_validate` directly when the exact `Simulation_Error`
value is needed.

## Ownership and lifetime

- `Eth_Call_Params` and its slices are borrowed for the call only. The request
  bytes built by `simulate_call_begin` copy everything they need before
  returning; inputs may be mutated or released afterward.
- Request bytes returned by `simulate_call_begin` are owned by the caller and
  deleted with the same allocator. `simulate_call_complete` borrows the response
  text; returned bytes own their data and remain valid after the response buffer
  is mutated or freed. Delete return bytes with the allocator used for the call.
- An `Rpc_Error` from either sync or complete is returned unchanged, including
  the node's raw `data` JSON. Its `message` and `data` are owned; release with
  `error_destroy(&err, allocator)`.
- Simple unescaped `"0x..."` results are decoded straight into the owned return
  slice without an intermediate JSON string copy. Escaped or non-string
  results fall back to the package's strict `decode_result_bytes` path.

## Session atomicity and OOM

`simulate_call_begin` validates params and builds the full request before
calling `async_session_ensure_storage` or `async_session_register`. Validation
failure and every allocation failure - request builder, validation scratch, or
zero-session storage - leave `async_session_len`, pending ids, capacity and
`next_id` unchanged, return no request bytes, and free all partial builder
storage. A full session or exhausted id range burns no id and no slot.

`simulate_call_complete` removes the pending id before response-cap, envelope,
id or result decoding checks, matching `async_complete`. Malformed, mismatched,
oversized, decode-failed and RPC-error responses are terminal; repeating the
completion returns `Transport_Error.Not_Found`.

## Measured costs

`mem.Tracking_Allocator` test measurements in this worktree for one request
with a 4-byte call data, `latest`, and one state account with one slot
(`request_bytes=333`):

| Operation | Allocator events | Requested bytes sum | Peak live bytes |
| --- | ---: | ---: | ---: |
| `simulate_call_begin` | 1 | 333 | 333 |
| `simulate_call_complete` (4-byte result) | 2 | 16 | 16 |
| `simulate_call` (sync, fixed custom transport) | 4 | 395 | 391 |

Begin validates and measures params once through the shared private helper,
allocates the complete prefix + params + closing request in one exact
allocation, and writes into that fixed buffer without resizing or a second
validation/measurement pass. Peak live bytes equal the final request length, so
there is no second payload copy. Larger duplicate lists still use their
one-time validation scratch. Complete holds the raw JSON result span and the
decoded return slice; simple results add no intermediate JSON string copy. Sync
includes the single request allocation plus the transport response, envelope
parse and return bytes; measured counts vary with transport.

## Verification

Tests in `simulate_call_test.odin` cover wire parity with the existing
`param_call_object` path, method/params exactness, input and response lifetime,
preserved raw `Rpc_Error.data`, capacity/cancel/stale/mismatched/oversized
completion semantics, and allocation-failure loops for sync, begin (including
validation scratch and zero-session storage) and complete with no slot leaks.
Pure protocol and WASM checks compile without platform-specific code.
