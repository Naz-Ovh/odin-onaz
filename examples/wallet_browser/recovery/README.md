# wallet_browser/recovery

Opt-in real Brave MV3 restart integration test for
`onaz:chain/evm/client` (`async_tx_recovery`), the existing browser Fetch
adapter, and `onaz:chain/wallet/browser` strict IndexedDB storage. It is
independent of `examples/wallet_browser` and does not modify its parent files
or default artifacts.

## Run

```sh
node examples/wallet_browser/recovery/build_wasm.cjs --check --strict
node examples/wallet_browser/recovery/build_wasm.cjs --strict --out /tmp/opencode/onaz_wallet_recovery.wasm
node examples/wallet_browser/recovery/run_brave.cjs --opt-in
# optional prebuilt module / retained temporary profile:
node examples/wallet_browser/recovery/run_brave.cjs --opt-in --wasm /tmp/opencode/onaz_wallet_recovery.wasm
node examples/wallet_browser/recovery/run_brave.cjs --opt-in --keep-temp
```

`build_wasm.cjs` defaults its output to the OS temp directory, builds with
`-o:speed -lto:thin -min-link-libs`, explicitly retains the required
`--export-if-defined` host callbacks (`default_context_ptr`,
`onaz_rpc_browser_{alloc,free,deliver}`,
`onaz_wallet_browser_{alloc,free,deliver}`), and asserts the exact export set
with `WebAssembly.Module.exports`. Its overlay deletes only repository
`*_test.odin` files (`core:testing`/native test imports are unsupported on
`js_wasm32`); no library source is excluded.

`run_brave.cjs` requires `--opt-in` and checks that `brave-browser` is
available on `PATH` before creating any temporary state. It creates an isolated
temporary Brave profile/extension and a loopback fixture server, assigns
deterministic distinct adapter tokens (`0x100000000001` phase 1,
`0x200000000002` phase 2), runs phase 1, waits for both the phase report and the
held-open `eth_sendRawTransaction` request, kills Brave while the send response
remains open, relaunches the same profile for phase 2, and removes the
temporary directory. Report and RPC request bodies are bounded to 64 KiB each;
oversized bodies fail cleanly. No external network, CDP, polling, or
checked-in wasm artifact is used. The worker strictly validates loopback URLs
and passes only a `redirect: "error"` fetch wrapper to the RPC host.

## Checks

- Phase 1: dummy EIP1559 fill/approve/verify via the loopback fixture reaches
  `Prepare`; strict IDB CAS saves the marker expected rev 0 -> rev 1 (`OZAT`,
   105 bytes: header, hash, signer, chain, nonce and origin); `async_tx_recovery_register_save` binds the exact
  prepare generation, deterministic host-owned session token, op id, and next
  revision; wrong token/op/generation/revision proofs are rejected; the correct
  commit arms one `eth_sendRawTransaction` matching the fixture vector exactly;
  the fixture holds its response open until browser shutdown.
- Phase 2 (same profile, fresh WASM/token): loads marker rev 1; performs the
  actual loopback `eth_chainId` RPC, decodes `event.result` directly with
  `rpc.decode_result_u64`, and verifies it before restoring/validating via
  `async_tx_recovery_unknown`; emits no action/approval or broadcast; stale CAS
  expected rev 0 conflicts without changing bytes; mismatched-hash cleanup is
  rejected; an explicit loopback `eth_getTransactionReceipt` lookup decodes
  `event.result` directly with `rpc.decode_result_receipt`, checking the
  explicit transaction hash plus mined block hash/number and
  sender/recipient/status identity; zero-byte tombstone CAS expected rev 1
  commits rev 2; stale expected rev 1 save conflicts; fixture send count stays
  exactly 1 and phase 2 RPC order is exactly `eth_chainId`,
  `eth_getTransactionReceipt`.
- Exact phase checks assert phase 1 completed=9 and phase 2 completed=16,
  phase-specific raw record shape/token, exact marker bytes, exact fixture raw
  transaction match, and RPC method order. Reports and console output expose
  only metadata and exact-match booleans, never raw signed transaction bytes or
  marker contents.

## Layout

- `main.odin`, `lifecycle.odin`: sample constants/state, startup, cleanup, and signals.
- `phase1.odin`, `phase2.odin`: phase-specific recovery, storage, and receipt handling.
- `rpc_events.odin`, `storage_events.odin`: browser Fetch adapter and storage event dispatch.
- `main_native.odin` (`#+build !js`): native-safe stub for the repository check.

## Limitations

- Crash timing is deterministic around marker CAS commit + send handoff with a
  held-open fixture response, not a mid-IndexedDB-transaction kill.
- The test uses the non-OWAL `pending.tx` slot and does not run the wallet OWAL
  codec; `examples/wallet_browser` covers OWAL.
- Tokens are deterministic test constants per phase; production hosts must use
  unique adapter-lifetime tokens.
- Browser freeze/kill behavior across real crash recovery and disk power-loss
  guarantees remain engine/OS responsibilities.
