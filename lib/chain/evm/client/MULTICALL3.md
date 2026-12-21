# Asynchronous Multicall3 aggregate3

`async_multicall3*.odin` adds typed asynchronous and browser Multicall3
requests and results on top of the caller-buffer `aggregate3` codec. The
query always supplies the deployment address and block explicitly; there is
no hidden canonical address or default block.

## Query and requests

```odin
q := Async_Multicall3_Query{
	contract = multicall3_address,
	calls    = calls,
	block    = rpc.Block_Tag_Name.Latest,
}
```

`contract` must be non-zero and `block` must be present; otherwise requests
fail with `Client_Error.Invalid_Params` before touching session state. The
`calls` slice is borrowed only while encoding the request. Request building
validates and encodes calls through `multicall3_aggregate3_required_bytes`
and `multicall3_aggregate3_calldata_buf`.

Native hosts use `async_multicall3_begin(&session, &q, allocator)`. It returns
one owned JSON-RPC request body for the host to send and delete. The temporary
encoded calldata is released before return.

Browser hosts prepare one adapter descriptor:

```odin
req, err := async_multicall3_request(&q, allocator)
if err != nil { return }
defer async_multicall3_request_destroy(&req)

id, err := fetch_adapter_begin_builder(
	&fetch, req.method, req.user, req.build,
)
```

The request owns its encoded calldata and state until
`async_multicall3_request_destroy`; call destroy after `begin_builder` returns.
The descriptor is move-only and its `method`, `user`, and `build` fields are
for the adapter call only.

## Results and lifetimes

Native completion uses `async_multicall3_complete(&session, &q, id, response,
allocator)`. Browser `Adapter_Event.result` handlers choose one of:

- `async_multicall3_decode_borrowed(&q, event.result, bytes_dst, views_dst,
  allocator)` writes one decoded ABI byte buffer and one view header slice
  into caller scratch. No allocation occurs for unescaped JSON results;
  `allocator` is used only to temporarily unescape escaped JSON strings,
  released before return. Returned views borrow `bytes_dst` and `views_dst`
  and remain valid only while those buffers are unchanged. Before any write,
  `bytes_dst` and `views_dst` are rejected with `Client_Error.Invalid_Params`
  if either aliases the other buffer, `raw_result`, `q.calls` descriptors, or
  borrowed `call_data`. Scratch capacity and hex-shape checks also reject
  before writes.
- `async_multicall3_decode_owned(&q, event.result, allocator)` returns an
  `Async_Multicall3_Owned_Result` safe to retain after the callback. Release
  it with `async_multicall3_result_destroy` using the same allocator.

An owned result owns exactly one decoded ABI byte buffer and one
`Multicall3_Result_View` header slice, independent of result count. Each
`results[i].return_data` is a view into that single buffer; there are no
per-result copies or per-result ownership records. Failed calls with
`allowFailure=true` retain their revert or failure data until the owned result
is destroyed.

Validation checks:

- exact result array length matches `len(q.calls)`;
- results are interpreted positionally by index;
- every `allowFailure=false` call must have `success=true`; a failed result
  for such a call returns `Client_Error.Invalid_Params`.

Positional validation cannot detect a server returning a same-length result
array in reordered order because entries carry no call identity. A rejected
ABI payload or `allowFailure` policy payload leaves `bytes_dst` and
`views_dst` as unspecified scratch; discard both buffers rather than reading
partial decoded data.

An invalid query is rejected before touching the session, leaving `id`
pending. Validly completed IDs are consumed terminally by RPC errors,
malformed responses, policy failures and OOM; retrying a consumed ID returns
`Transport_Error.Not_Found`. All failure paths release temporary allocations.

## Tests and measurement

Native/WASM strict checks and tests cover wire parity with the existing
`Async_Call_Query` path, explicit contract/block validation, browser descriptor
builder parity, request/owned/borrowed lifetimes, stale and cancelled IDs,
allocation failure injection, escaped JSON OOM, exact count/order and
allowFailure validation, mixed success/failure results and zero-allocation
borrowed decoding.

Release benchmark (8 calls, 1,572-byte calldata, 1,376-byte result wire):

| Path | Time | Allocations |
|---|---:|---:|
| Request existing `Async_Call_Query` | ~7.1 µs | 9 |
| Request `async_multicall3_begin` | ~7.4 µs | 10 |
| Result existing `async_call_result` ABI path | ~5.3 µs | 28 |
| Result owned decode | ~3.8 µs | 2 |
| Result borrowed decode | ~4.8 µs | 0 |

The request path spends one additional allocation on temporary aggregate3
calldata; owned result decoding allocates two buffers independent of call
count, and borrowed decoding allocates nothing for unescaped JSON.
