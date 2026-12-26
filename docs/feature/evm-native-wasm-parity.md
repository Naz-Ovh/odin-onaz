# EVM native and browser parity

Reviewed on 2026-12-26 against `91ee61b`. All paths are relative
to the repository root. Compiling for `js_wasm32` is not counted as working.

## Labels

- **Runtime-tested**: a test on that platform actually runs the path and passes.
- **Compiles only**: checked for `js_wasm32` by `tools/gate` (`-- check-wasm`),
  with no runtime suite executing it.
- **Needs host adapter**: the platform path exists, but the host must supply a
  transport or bridge that the library does not provide.
- **Missing**: no working platform path exists.
- **Platform-specific by design**: the code intentionally exists on one platform
  only (for example browser Fetch/WebSocket adapters or native file storage).

Native evidence points to the sibling `*_test.odin` test that covers the
capability. Browser evidence points to the `examples/*` suite that executes it
under `js_wasm32`. Rows that run in Node's `js_wasm32` runtime are marked as
such; the real-browser suites use Brave.

## Parity matrix

| Capability | Native | Browser (`js_wasm32`) | Evidence (native; browser) |
| --- | --- | --- | --- |
| Primitives (U256/I256, Address, Hash, keccak, units) | Runtime-tested | Runtime-tested (subset) | N: `lib/chain/evm/types/u256_test.odin:8`, `lib/chain/evm/types/i256_test.odin:9`, `lib/chain/evm/types/types_test.odin:6`, `lib/chain/evm/types/u256_test.odin:318`; B: `examples/evm_browser/aa_test/main.odin:70`, `examples/evm_browser/api.odin:69` |
| ABI encode/decode, events, reverts, JSON ABI | Runtime-tested | Runtime-tested | N: `lib/chain/evm/abi/abi_test.odin:266`, `lib/chain/evm/abi/abi_decode_test.odin:33`, `lib/chain/evm/abi/abi_events_test.odin:18`, `lib/chain/evm/abi/abi_json_test.odin:21`; B: `examples/evm_browser/aa_test/main.odin:111`, `examples/evm_browser/contract_test/main.odin:61`, `:141` |
| Solidity ABI wrapper generator (`tools/abigen`, `staticgen`, example) | Runtime-tested | Platform-specific by design (build-time native tool) | N: `tools/abigen/abigen_test.odin:62`, `tools/abigen/staticgen/staticgen_test.odin:233`, `tools/abigen/example/main.odin:31`; B: no browser suite for generated output |
| EIP-191 / EIP-712 typed-data hashing and signing | Runtime-tested | Runtime-tested | N: `lib/chain/evm/eip712/eip712_test.odin:53`, `:82`; B: `examples/evm_browser/signing_test/signing_hash.odin:41`, `:120`, `:153` |
| Transactions and signing (Legacy/2930/1559/7702, local signer) | Runtime-tested | Runtime-tested | N: `lib/chain/evm/tx/tx_test.odin:325`, `:388`, `:438`, `:501`, `lib/chain/evm/signer/signer_test.odin:26`, `:59`; B: `examples/evm_browser/signing_test/signing_tx.odin:42`, `:166`, `:283`, `examples/evm_browser/signing_test/signing_wallet.odin:65` |
| JSON-RPC 2.0 codec and typed calls (mock/custom/frame-source transports) | Runtime-tested | Runtime-tested (behind browser adapters) | N: `lib/chain/evm/rpc/protocol_test.odin:158`, `lib/chain/evm/rpc/calls_test.odin:110`; B: `examples/evm_browser/main.odin:143`, `examples/evm_browser/api.odin:154` |
| Native HTTP/WebSocket socket transports and HTTP keep-alive pool (`pool_close_idle`) | Runtime-tested at `net/http`/`net/ws` layer (loopback); EVM live URL opt-in | Platform-specific by design (browser adapters) | N: `lib/net/http/pool_test.odin:205`, `lib/net/http/pool_close_idle_test.odin:8`, `lib/net/ws/ws_test.odin:364`, `lib/chain/evm/rpc/live_test.odin:10`, `lib/chain/evm/rpc/live_ws_test.odin:11`; B: `lib/net/jsonrpc/transport_http_js.odin:66`, `lib/net/jsonrpc/ws_socket_js.odin:52` |
| Browser Fetch / WebSocket / EIP-1193 provider adapters | Platform-specific by design (`#+build js`) | Runtime-tested | N: `lib/chain/evm/rpc/browser/fetch.odin:1`, `lib/chain/evm/rpc/browser/ws.odin:1`, `lib/chain/evm/rpc/browser/provider.odin:1`; B: `examples/evm_browser/main.odin:451`, `:482`, `:512` |
| Fetch policy (timeouts, retries, failover) | Runtime-tested | Runtime-tested | N: `lib/chain/evm/rpc/async_policy_test.odin:134`, `:329`; B: `examples/evm_browser/fetch_policy_test/main.odin:447`, `:515` |
| Async session and event-driven operations | Runtime-tested | Runtime-tested | N: `lib/chain/evm/rpc/async_test.odin:37`, `:115`; B: `examples/evm_browser/main.odin:143`, `:376`, `examples/evm_browser/api.odin:509` |
| Contract calls, typed `contract_function` wrappers and revert decoding | Runtime-tested | Runtime-tested | N: `lib/chain/evm/client/contract_function_test.odin:132`, `lib/chain/evm/client/client_test.odin:357`; B: `examples/evm_browser/contract_test/main.odin:141`, `:230` |
| ERC-20/721/1155 reads, metadata, batch and permit reads | Runtime-tested | Runtime-tested | N: `lib/chain/evm/client/tokens_test.odin:55`, `lib/chain/evm/client/async_nft_test.odin:98`, `lib/chain/evm/client/async_nft_batch_test.odin:155`, `lib/chain/evm/client/async_token_metadata_test.odin:97`, `lib/chain/evm/client/async_permit_test.odin:48`; B: `examples/evm_browser/nft_test/main.odin:459`, `:530`, `:548`, `:614`, `examples/evm_browser/api.odin:164` |
| ERC-20/721/1155 writes, approvals, safe transfers, EIP-2612 permit calldata | Runtime-tested | Runtime-tested (writes; permit calldata compiles only) | N: `lib/chain/evm/client/tokens_test.odin:9`, `lib/chain/evm/client/erc721_approval_test.odin:70`, `:146`, `lib/chain/evm/client/erc1155_batch_test.odin:95`, `lib/chain/evm/client/nft_requests_test.odin:69`, `lib/chain/evm/client/erc20_permit_test.odin:91`; B: `examples/evm_browser/signing_test/signing_tokens.odin:61`, `:88`, `:146`, `examples/evm_browser/signing_test/signing_wallet.odin:40`, `:65` |
| Multicall3 aggregate3 | Runtime-tested | Runtime-tested | N: `lib/chain/evm/client/tokens_test.odin:94`, `lib/chain/evm/client/async_multicall3_test.odin:187`; B: `examples/evm_browser/multicall3_test/main.odin:248`, `:152` |
| Simulation (`eth_call` state/block overrides) | Runtime-tested | Runtime-tested | N: `lib/chain/evm/rpc/simulation_test.odin:84`, `:117`, `lib/chain/evm/client/contract_simulation_test.odin:332`; B: `examples/evm_browser/simulation_test/main.odin:593`, `:595` |
| Wallet core (import, derive, lock/unlock, OWAL, accounts) | Runtime-tested | Runtime-tested | N: `lib/chain/wallet/wallet_test.odin:210`, `:488`; B: `examples/wallet_browser/main.odin:372`, `:512`, `:538`; `examples/wallet_browser/run_brave.cjs --opt-in` |
| Native wallet file persistence (`wallet_save`/`wallet_load`) | Runtime-tested | Platform-specific by design (`#+build !js`) | N: `lib/chain/wallet/wallet_test.odin:210`, `lib/chain/wallet/storage_bytes_test.odin:271`; B: `lib/chain/wallet/storage_file.odin:2` |
| Browser IndexedDB storage adapter | Platform-specific by design (`#+build js`) | Runtime-tested (real Brave) | N: `lib/chain/wallet/browser/adapter.odin:1`; B: `examples/wallet_browser/main.odin:427`, `:512`; `examples/wallet_browser/run_brave.cjs --opt-in` |
| Transaction crash recovery (`async_tx_recovery`) | Runtime-tested | Runtime-tested (real Brave crash/restart) | N: `lib/chain/evm/client/async_tx_recovery_test.odin:271`, `:364`; B: `examples/wallet_browser/recovery/phase1.odin:176`, `examples/wallet_browser/recovery/phase2.odin:40`; `recovery/run_brave.cjs --opt-in` |
| EIP-1193 wallet request router, permissions, approvals (sync and async) | Runtime-tested | Runtime-tested (async router over Fetch/provider) | N: `lib/chain/evm/client/eip1193_permissions_test.odin:54`, `lib/chain/evm/client/eip1193_test.odin:43`, `lib/chain/evm/client/eip1193_exact_switch_test.odin:137`, `lib/chain/evm/client/eip1193_async_test.odin:158`; B: `examples/evm_browser/wallet_router_test/main.odin:192`, `examples/evm_browser/wallet_router_test/driver.odin:36`, `:155` |
| Passkeys (`crypto/webauthn`): assertion verify and registration flow | Runtime-tested | Runtime-tested (assertion verify and extension registration; Odin registration verify compiles only) | N: `lib/crypto/webauthn/assertion_test.odin:146`, `lib/crypto/webauthn/registration_test.odin:167`; B: `examples/webauthn_browser/main.odin:115`, `examples/webauthn_browser/run_brave.cjs:185`, `examples/webauthn_browser/extension_fixture.cjs:220` |
| ERC-4337 userOp hash, packing, gas, discovery, send result, receipts | Runtime-tested | Runtime-tested (in-WASM logic) | N: `lib/chain/evm/client/user_operation_test.odin:137`, `lib/chain/evm/client/bundler_request_test.odin:82`, `lib/chain/evm/client/bundler_gas_test.odin:104`, `lib/chain/evm/client/bundler_discovery_test.odin:138`; B: `examples/evm_browser/aa_test/main.odin:253`, `:274`, `:332`, `:363`, `:394` |
| ERC-4337 bundler RPC client flow (estimate/send/receipt tracker/policy) | Runtime-tested | Runtime-tested (Fetch/provider) | N: `lib/chain/evm/client/bundler_client_test.odin:220`, `:408`, `lib/chain/evm/client/bundler_tracker_test.odin:204`; B: `examples/evm_browser/bundler_test/flow.odin:190`, `:199`, `examples/evm_browser/bundler_test/tracker.odin:82` |
| EIP-7702 authorization, envelope, signing and pre-verified ERC-4337 request | Runtime-tested | Runtime-tested (signing and pre-verified request; authorization verifier compiles only) | N: `lib/chain/evm/tx/tx_test.odin:501`, `lib/chain/evm/signer/signer_test.odin:59`, `lib/chain/evm/client/user_operation_test.odin:168`; B: `examples/evm_browser/signing_test/signing_tx.odin:283`, `:388`, `examples/evm_browser/aa_test/bundler_7702.odin:14`, `examples/evm_browser/bundler_test/flow.odin:188` |
| EIP-5792 codecs, policy, handler, batch registry and wallet_calls router | Runtime-tested | Runtime-tested | N: `lib/chain/evm/eip5792/calls_test.odin:115`, `lib/chain/evm/eip5792/wallet_handler_test.odin:65`, `lib/chain/evm/wallet_calls/router_test.odin:255`, `lib/chain/evm/wallet_calls/async_router_test.odin:54`; B: `examples/evm_browser/aa_test/main.odin:465`, `:489`, `:535`, `examples/evm_browser/wallet_router_test/driver.odin:273` |
| Subscriptions (`eth_subscribe` newHeads/logs) | Runtime-tested with Ws frame source; live socket opt-in | Runtime-tested (opt-in `EVM_WS_SUBSCRIPTIONS=true`) | N: `lib/chain/evm/rpc/subscription_test.odin:157`, `:215`, `lib/chain/evm/rpc/live_ws_test.odin:11`; B: `examples/evm_browser/ws_subscription_test/main.odin:272`, `:299`, `:339`, `examples/evm_browser/ws_subscription_test/fixtures.cjs:68` |
| Subscriptions and indexing: log planner, canonical cursor, live indexer | Runtime-tested | Runtime-tested | N: `lib/chain/evm/indexer/log_range_test.odin:7`, `lib/chain/evm/indexer/log_cursor_test.odin:43`, `lib/chain/evm/indexer/log_live_test.odin:13`; B: `examples/evm_browser/aa_test/main.odin:616`, `:653`, `:692` |
| ENS normalization, namehash, DNS encoding, calldata and decoders | Runtime-tested | Runtime-tested (via async request builders/decoders) | N: `lib/chain/evm/ens/ens_test.odin:30`, `:227`, `lib/chain/evm/ens/ensip15_test.odin:194`; B: `examples/evm_browser/ens_test/main.odin:260`, `:275`, `:287` |
| ENS synchronous high-level resolution (`resolve_address`/`lookup_address`/`get_text`) | Runtime-tested | Needs host adapter (sync `rpc.call`; async path is runtime-tested) | N: `lib/chain/evm/ens/ens_test.odin:227`, `:259`; B: `lib/chain/evm/ens/resolve.odin:42` |
| Async ENS resolution (`async_resolve_address`, `async_get_text`, `async_lookup_address`) | Runtime-tested | Runtime-tested (Fetch adapter) | N: `lib/chain/evm/ens/async_resolve_test.odin:13`, `:185`, `lib/chain/evm/ens/async_lookup_test.odin:10`, `:142`; B: `examples/evm_browser/ens_test/main.odin:260`, `:275`, `:287` |
| SIWE message parse/format/sign and EOA verify | Runtime-tested | Runtime-tested | N: `lib/chain/evm/siwe/siwe_test.odin:44`, `:244`; B: `examples/evm_browser/signing_test/signing_siwe.odin:54`, `:157`, `:199` |
| SIWE EIP-1271 and ERC-6492 async verification | Runtime-tested | Runtime-tested | N: `lib/chain/evm/siwe/async_eip1271_test.odin:129`, `lib/chain/evm/siwe/async_erc6492_test.odin:193`; B: `examples/evm_browser/aa_test/main.odin:143`, `:196` |
| EIP-1193 provider events (opt-in build) | Platform-specific by design (`#+build js`) | Runtime-tested (opt-in `EVM_PROVIDER_EVENTS=true`) | N: `lib/chain/evm/rpc/browser/provider_events.odin:1`; B: `examples/evm_browser/provider_events_test/main.odin:205` |
| EIP-6963 explicit provider discovery (`discovery.js`) | Platform-specific by design (browser JS helper) | Platform-specific by design (JS module; Node test only, no `js_wasm32` suite) | N: `lib/chain/evm/rpc/browser/discovery.js:338`; B: `lib/chain/evm/rpc/browser/discovery_test.cjs:155` |
| EIP-8141 frame transactions (experimental draft package) | Runtime-tested | Compiles only (`check-wasm`; no browser suite) | N: `lib/chain/evm/frame_tx/vectors_test.odin:203`, `lib/chain/evm/frame_tx/builder_test.odin:159`, `lib/chain/evm/frame_tx/static_constraints_test.odin:49`; B: `tools/gate/main.odin:46` |
| secp256k1 ECDSA sign/verify/recover binding | Runtime-tested | Runtime-tested | N: `lib/crypto/secp256k1/secp256k1_test.odin:156`, `:196`; B: `examples/evm_browser/signing_test/signing_tx.odin:73`, `examples/evm_browser/signing_test/signing_hash.odin:179` |

## Browser runtime results

All suites ran on 2026-12-26 on `91ee61b` and passed (exit code 0). The three
`run_brave.cjs` suites ran in the real Brave browser.

| Suite | Command | Result |
| --- | --- | --- |
| `examples/evm_browser/run_node.cjs` (default) | `node examples/evm_browser/build_wasm.cjs --strict && node examples/evm_browser/run_node.cjs examples/evm_browser/evm_browser.wasm` | completed=22, failed=0 |
| `examples/evm_browser/run_node.cjs --with-client` | `node examples/evm_browser/build_wasm.cjs --strict --with-client --out:/tmp/opencode/evm_browser_client.wasm && node examples/evm_browser/run_node.cjs --with-client /tmp/opencode/evm_browser_client.wasm` | completed=27, failed=0 |
| `examples/evm_browser/aa_test/run_node.cjs` | `node examples/evm_browser/aa_test/run_node.cjs` | 238 assertions |
| `examples/evm_browser/bundler_test/run_node.cjs` | `node examples/evm_browser/bundler_test/run_node.cjs` | 540 assertions |
| `examples/evm_browser/contract_test/run_node.cjs` | `node examples/evm_browser/contract_test/run_node.cjs` | 46 assertions |
| `examples/evm_browser/ens_test/run_node.cjs` | `node examples/evm_browser/ens_test/run_node.cjs` | 65 assertions |
| `examples/evm_browser/fetch_policy_test/run_node.cjs` | `node examples/evm_browser/fetch_policy_test/run_node.cjs` | 674 assertions |
| `examples/evm_browser/multicall3_test/run_node.cjs` | `node examples/evm_browser/multicall3_test/run_node.cjs` | 47 assertions |
| `examples/evm_browser/nft_test/run_node.cjs` | `node examples/evm_browser/nft_test/run_node.cjs` | 784 assertions |
| `examples/evm_browser/provider_events_test/run_node.cjs` | `node examples/evm_browser/provider_events_test/run_node.cjs` | 159 assertions |
| `examples/evm_browser/signing_test/run_node.cjs` | `node examples/evm_browser/signing_test/run_node.cjs` | 238 assertions |
| `examples/evm_browser/simulation_test/run_node.cjs` | `node examples/evm_browser/simulation_test/run_node.cjs` | 519 assertions |
| `examples/evm_browser/wallet_router_test/run_node.cjs` | `node examples/evm_browser/wallet_router_test/run_node.cjs` | 68 assertions |
| `examples/evm_browser/ws_subscription_test/run_node.cjs` | `node examples/evm_browser/ws_subscription_test/run_node.cjs` | 139 assertions |
| `examples/wallet_browser/run_brave.cjs` | `node examples/wallet_browser/run_brave.cjs --opt-in` | ok, 2 phases, 14 and 8 completed |
| `examples/wallet_browser/recovery/run_brave.cjs` | `node examples/wallet_browser/recovery/run_brave.cjs --opt-in` | ok, 2 phases, 9 and 16 completed |
| `examples/webauthn_browser/run_brave.cjs` | `node examples/webauthn_browser/run_brave.cjs --opt-in` | ok, status 0 |
| `lib/crypto/secp256k1/example_wasm/run_node.cjs` | `odin build lib/crypto/secp256k1/example_wasm -collection:onaz=lib -target:js_wasm32 -out:/tmp/opencode/example_wasm.wasm && node lib/crypto/secp256k1/example_wasm/run_node.cjs /tmp/opencode/example_wasm.wasm` | recovered vector ok |

Related Node-only browser-module checks:

| Suite | Command | Result |
| --- | --- | --- |
| `lib/chain/evm/rpc/browser/discovery_test.cjs` | `node lib/chain/evm/rpc/browser/discovery_test.cjs` | 10 of 10 |
| `lib/crypto/webauthn/browser/passkey_assertion_test.cjs` | `node lib/crypto/webauthn/browser/passkey_assertion_test.cjs` | 12 of 12 |

## Gaps worth closing

Ordered by value to a wallet or dapp developer. Sizes: S small, M medium, L large.
Every gap below is open in current main.

| # | Gap | Platform | Size | Why it matters |
| --- | --- | --- | --- | --- |
| 1 | Browser runtime test for `client.bundler_7702_verify_authorization` and rejection of unverified EIP-7702 userOps before send | Browser | M | The browser suites use pre-verified fixtures (`examples/evm_browser/aa_test/bundler_7702.odin:25`, `examples/evm_browser/bundler_test/ops.odin:145`); the verifier and pre-send validation run only natively (`lib/chain/evm/client/bundler_7702_test.odin:121`, `lib/chain/evm/client/bundler_client_test.odin:366`). |
| 2 | Browser/WASM runtime test for `webauthn.verify_registration_none` | Browser | S | The Brave extension flow creates a real registration and validates it in JS/WebCrypto (`examples/webauthn_browser/extension_fixture.cjs:220`), but the Odin verifier (`lib/crypto/webauthn/registration.odin:443`) is never called in `js_wasm32` (`examples/webauthn_browser/main.odin:115` only verifies assertions). |
| 3 | Browser/WASM coverage for EIP-5792 handler lifecycle and recovery snapshots (`mark_*`, `export_recovery`, `import_recovery`) | Browser | M | `wallet_router_test` initializes the handler and covers send/status/approval (`examples/evm_browser/wallet_router_test/main.odin:336`), but no browser suite calls the state transitions in `lib/chain/evm/eip5792/wallet_handler.odin:513` or recovery codecs in `lib/chain/evm/eip5792/wallet_handler_recovery.odin:243`. |
| 4 | Real-browser/WASM suite for EIP-6963 discovery and explicit provider selection through `host.js` | Browser | M | Only the Node JS test covers `create_discovery` (`lib/chain/evm/rpc/browser/discovery_test.cjs:155`); no suite under `examples/` loads `discovery.js` in Brave or in a `js_wasm32` module. |
| 5 | Browser/WASM runtime test for `provider_error_parse` structured EIP-1193 error classification | Browser | S | Native tests cover all code classes (`lib/chain/evm/rpc/provider_errors.odin:51`, `lib/chain/evm/rpc/provider_errors_test.odin:7`); no examples suite calls `provider_error_parse` on real provider rejections. |
| 6 | Browser runtime test for EIP-2612 permit calldata/request helpers | Browser | S | `erc20_permit_calldata_buf` and `erc20_permit_request` are native-tested (`lib/chain/evm/client/erc20_permit.odin:30`, `lib/chain/evm/client/erc20_permit_test.odin:91`). `nft_test` exercises only nonces and DOMAIN_SEPARATOR reads (`examples/evm_browser/nft_test/main.odin:614`). |
| 7 | Loopback runtime test for EVM RPC `Http_Transport` and `Ws_Transport` wrappers | Native | M | `net/http` pool and `net/ws` have loopback tests (`lib/net/http/pool_test.odin:205`, `lib/net/ws/ws_test.odin:364`), but the EVM RPC live tests still skip without URL defines (`lib/chain/evm/rpc/live_test.odin:10`, `lib/chain/evm/rpc/live_ws_test.odin:11`) and do not exercise the wrappers over a local server by default. |
| 8 | Browser runtime suite for EIP-8141 draft frame transactions | Browser | M | `frame_tx` is native-tested and only type-checked for WASM (`lib/chain/evm/frame_tx/README.md:3`, `tools/gate/main.odin:46`). The draft package is experimental and isolated from stable wallet/RPC paths. |

## Notes and limits

- Browser rows marked Runtime-tested have a suite under `examples/` that calls
  the path in `js_wasm32`; lines above identify the suite entry.
- Suites use loopback fixtures or in-WASM deterministic data. No suite uses a
  live chain, live wallet, production key or public network.
- The wallet browser suites cover the focused paths listed above; they do not
  claim browser disk retention beyond IndexedDB engine behavior.
- The WebAuthn browser suite verifies assertions in Odin WASM and exercises
  registration creation in a real extension page. The Odin registration
  verifier is native-tested only and compiles for `js_wasm32`.
- `examples/evm_browser/api.odin` and the `--with-client` build are additive.
  The default sample stays at 22/18 jobs; `--with-client` is 27/23.
- Provider events (`EVM_PROVIDER_EVENTS=true`) and WebSocket subscriptions
  (`EVM_WS_SUBSCRIPTIONS=true`) are opt-in build defines. Default builds keep
  the original paths.
- `lib/chain/evm/frame_tx` is an experimental EIP-8141 draft package. Stable
  `tx`, `client` and `rpc` packages do not import it.
- The top-level `examples/evm_browser/run_node.cjs` and
  `lib/crypto/secp256k1/example_wasm/run_node.cjs` need a built WASM module.
  The per-suite `run_node.cjs` scripts build temporary modules themselves.
