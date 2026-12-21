# onaz:chain/wallet/browser

Optional `js_wasm32` browser host adapter for durable opaque wallet blobs in
IndexedDB. It stores one bounded byte slice per isolated database/slot with
strict transaction durability and optimistic revision CAS. It contains no
wallet codec, password handling, logging, network access or secret keys.

The Odin package is `wallet_browser`; all Odin files carry `#+build js`.
Import it explicitly only in browser/wallet builds:

```odin
import wallet_browser "onaz:chain/wallet/browser"
```

## Byte codec boundary

This package treats saved bytes as opaque and never interprets them. The
encrypted wallet byte codec is provided by `onaz:chain/wallet` and is outside
this adapter:

- `wallet_to_bytes(w, allocator)` — allocating OWAL encode
- `wallet_bytes_encode(w, dst)` — caller-buffer OWAL encode
- `wallet_from_bytes(data, allocator)` — strict OWAL decode returning a locked wallet

The codec cap is 1 MiB (`MAX_BLOB_BYTES` here). The adapter accepts only
bounded opaque bytes; it does not derive keys, encrypt, decrypt, or expose
plaintext wallet material. Never store passwords, seed phrases, private keys
or recovery secrets in the blob, JS, or IndexedDB outside the wallet codec’s
encrypted format.

Recommended isolated slots:

| Purpose | Suggested slot key |
| --- | --- |
| Encrypted wallet OWAL bytes | `wallet.owal` |
| Opt-in separate recovery metadata blob | `recovery.metadata` |

Database and slot names are caller-supplied non-empty valid UTF-8 strings, at
most 256 bytes each. Invalid UTF-8 names are rejected with `.Invalid_Params`
before crossing the bridge; the host decoder is fatal so malformed bytes can
never alias a different name through replacement characters. Use one database
per application namespace and never share a slot between wallet and recovery
data.

## Odin API

```odin
MAX_BLOB_BYTES :: u64(1 << 20)
MAX_NAME_BYTES :: 256
MAX_REVISION   :: u64(9007199254740991)

Status :: enum i32 {
    Ok, NotFound, Conflict, Too_Large, Corrupt, Io_Failed, Blocked,
    Not_Configured, Busy, Closed, Unsupported_Durability, Version_Changed,
    Invalid_Params, Revision_Overflow, Overflow, Allocation_Failed, Internal,
}

wallet_storage_init(options := Wallet_Storage_Options{}, allocator := context.allocator)
    -> (Wallet_Storage, Status)
wallet_storage_load(adapter) -> (u64, Status)
wallet_storage_save(adapter, blob: []u8, expected_revision: u64) -> (u64, Status)
wallet_storage_pending(adapter) -> bool
wallet_storage_destroy(adapter)
```

`Wallet_Storage_Options` contains `database`, `slot`, `max_bytes`, `user`, and
`on_event`. `database` and `slot` are borrowed only during init; `on_event`
must be non-nil. `max_bytes == 0` defaults to and is capped by
`MAX_BLOB_BYTES`; larger values return `.Too_Large`.

`Wallet_Storage` is a move-only handle. Its zero value is inert and safe to
destroy. Init allocates heap state and opens one JS channel handle; the
IndexedDB connection opens lazily on the first operation. At most one
operation is in flight per adapter; a second start returns `.Busy` without
copying data or consuming an op id. Op ids start at 1, increase monotonically
and never recycle, bounded by `MAX_REVISION` (`.Overflow` beyond it).

`wallet_storage_destroy` unregisters the handle, tells JS to abort pending
work and close the connection, and releases state. No callback is delivered
after destroy. Destroy suppresses callbacks but does not guarantee rollback: a
save transaction that already committed before close/abort remains committed,
so callers must reload and resolve conflicts through CAS after restart. Destroy
is safe from inside a callback: state release is deferred until the callback
returns, and the adapter pointer is cleared immediately. A callback may start a
new load/save after the completed one; op ids remain monotonic.

Terminal events arrive only through `on_event`:

```odin
Wallet_Storage_Event {
    op_id: u64,
    operation: Operation, // Load or Save
    status: Status,
    revision: u64,
    bytes: []u8, // borrowed callback-only bytes for successful Load
}
```

Returned `bytes` are borrowed for the callback only; decode them inside the
callback or clone them, then discard. Successful Save carries its committed
revision and empty `bytes`.

## IndexedDB storage contract

Database version is 1, object store is `blobs`, and the record is keyed by the
isolated slot string:

```text
{ version: 1, revision: <safe integer >= 1>, bytes: Uint8Array }
```

- **Load:** single `readonly` transaction gets the slot. Missing slot completes
  `.NotFound` with revision `0`; valid record completes `.Ok` only after the
  transaction completes successfully. Malformed records complete `.Corrupt`;
  stored bytes above `max_bytes` complete `.Too_Large` before transfer.
- **Save / CAS:** `expected_revision == 0` targets a missing slot. One
  `readwrite` transaction with `{ durability: "strict" }` reads the current
  record, verifies its format/revision, rejects a mismatch as `.Conflict`
  without writing, then puts revision `expected_revision + 1`. Success is
  delivered only from the transaction `oncomplete` event. There is no
  automatic merge or retry; callers reload and reapply changes on conflict.
- **Strict durability:** the transaction is created with
  `durability: "strict"` and its reflected `tx.durability` must equal
  `"strict"`. If transaction creation throws for the option or the engine
  reports a different durability, the operation aborts/completes with
  `.Unsupported_Durability`; the adapter never silently falls back.
- **Blocked / versionchange / close:** open `blocked` completes with `.Blocked`.
  If a blocked/closed open later reaches `upgradeneeded`, the upgrade
  transaction is aborted instead of committing an empty version-1 database, and
  any later open success closes its connection. A `versionchange` event closes
  the connection, fails any pending operation with `.Version_Changed`, and
  makes later operations fail with `.Version_Changed` until reinitialized. An
  unexpected database `close` event fails pending operations and later starts
  with `.Closed` until reinitialized. No polling or timeouts are used.
- **Shutdown races:** JS channel deletion/close checks channel and pending-entry
  identity around every async event. Closed channels ignore late callbacks and
  never deliver after destroy; stale delivery frees its transfer allocation
  without invoking the callback.
- **No IndexedDB:** init with no available `indexedDB` factory returns
  `.Not_Configured` explicitly; all storage failures use named statuses rather
  than silent success.

Statuses are explicit numeric names shared by Odin and JS: `.Invalid_Params`
covers bad names/options/UTF-8, `.Not_Configured` means no IndexedDB factory is
available, `.Blocked` is a blocked open, `.Version_Changed` is a schema
versionchange, `.Closed` is an unexpected connection close or destroyed
adapter, `.Unsupported_Durability` is missing strict transaction support, and
`.Conflict` is a CAS mismatch. All revisions and op ids are JavaScript safe
integers (`<= 2^53 - 1`); values above the bound are rejected
(`.Revision_Overflow`/`.Overflow`) instead of wrapping.

## JS host bridge

`host.js` is a dependency-free UMD module exposing `onazWalletHost` (and
`module.exports` in Node). It installs import module `onaz_wallet_bridge`:

```js
const wmi = new odin.WasmMemoryInterface();
wmi.setIntSize(4);
const imports = {
    ...odin.setupDefaultImports(wmi, null, wmi.memory),
    ...onazWalletHost.create_imports(wmi, {}),
};
const { instance } = await WebAssembly.instantiate(bytes, imports);
wmi.setExports(instance.exports);
wmi.setMemory(instance.exports.memory);
instance.exports._start();
```

Set `wmi` exports and memory before calling `_start()`. The host owns
`onaz_wallet_browser_alloc`, `onaz_wallet_browser_free` and
`onaz_wallet_browser_deliver` exports. Odin exported callbacks receive the
hidden default context as the trailing argument. `create_imports` optional
`indexedDB` option overrides the global `IDBFactory` for isolated tests.

Host ABI:

| Direction | Name | Contract |
| --- | --- | --- |
| JS import | `bridge_wallet_open(database_ptr, database_len, slot_ptr, slot_len, max_bytes)` | Returns non-zero handle, or `0` when IndexedDB/name/limits are unavailable |
| JS import | `bridge_wallet_close(handle)` | Closes channel, aborts pending transaction, drops late events |
| JS import | `bridge_wallet_load(handle, op_id)` | Starts one load; returns immediate status |
| JS import | `bridge_wallet_save(handle, op_id, blob_ptr, blob_len, expected_revision)` | Copies opaque bytes synchronously, bounds length, returns immediate status |
| Odin export | `onaz_wallet_browser_alloc(size)` | Allocates bounded load transfer buffer for JS |
| Odin export | `onaz_wallet_browser_free(ptr, size)` | Frees a prior transfer buffer |
| Odin export | `onaz_wallet_browser_deliver(handle, op_id, status, revision, ptr, len)` | Delivers exactly one terminal result; Odin frees transfer after callback |

Bridge bounds:

- Database/slot names are 1..256 valid UTF-8 bytes (invalid bytes are rejected
  with `.Invalid_Params`, no lossy decoding); blobs are
  `<= max_bytes <= 1 MiB` and transfer lengths fit `i32`. Oversize save
  requests fail before copying; transfer lengths are checked before every raw
  Odin slice conversion.
- Save copies the wasm borrow once into a JS-owned `Uint8Array` before returning
  from the import, so later `memory.grow` or allocator reuse cannot alter a
  pending record. IndexedDB structured clone still copies on `put`.
- Load results are allocated in Odin wasm memory only after transaction success
  and after checking `max_bytes`; the memory view is created after the
  allocation so `memory.grow` is handled correctly. Odin frees the transfer
  buffer after the callback. If creating the memory view or copying bytes into
  it throws, the host frees the original allocation once, resets the pointer to
  zero and delivers `.Allocation_Failed` with no bytes.
- Host never logs, never prints secrets, never creates timers, and never stores
  passwords or derived keys. It only stores opaque bounded bytes supplied by
  the application.
- These bounds apply to adapter logic, Odin transfer buffers and stored blob
  size. Browser/JS/IndexedDB memory — structured-clone copies, engine caches,
  GC heap, wasm linear-memory growth, profile quotas and disk cache — is outside
  adapter control and can exceed the 1 MiB logical cap; measure the whole
  browser profile separately.

## Manifest V3 service worker setup

Bundle `odin.js`, `host.js` and the wasm binary with the extension. In a classic
service worker set the Odin runtime alias before loading scripts:

```js
globalThis.window = globalThis;
importScripts("odin.js", "host.js");
```

Treat worker restart as a new adapter and new wallet state; load the locked
record again and unlock with user input. No network permissions are needed for
IndexedDB storage. If the wasm uses fetch/WebSocket adapters too, follow their
own CSP and host-permission guidance.

## Files

| File | Purpose |
| --- | --- |
| `adapter.odin` | Odin options, statuses, handle lifecycle, bounded load/save API and event delivery |
| `bridge.odin` | JS import ABI, exported alloc/free/deliver callbacks and route registry |
| `host.js` | Dependency-free IndexedDB CAS/strict-durability bridge (no DOM globals) |
| `README.md` | This contract |
