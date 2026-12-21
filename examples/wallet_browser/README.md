# wallet_browser

Opt-in real Brave MV3 end-to-end sample for `onaz:chain/wallet` and
`onaz:chain/wallet/browser` on `js_wasm32`. It uses only the public dummy
BIP-39 test mnemonic, `LIGHT_KDF` and a fresh temporary profile. It never
uses live credentials, CDP, remote network access or polling.

## Files

| File | Purpose |
| --- | --- |
| `main.odin` (`#+build js`) | Two-phase WASM sample: byte-codec wallet, adapter edge checks and locked restore |
| `main_native.odin` (`#+build !js`) | Native-safe stub for the repository gate |
| `build_wasm.cjs` | Release WASM build with test-file overlay, explicit LTO exports and exact export-set assertion; default output goes to OS temp |
| `run_brave.cjs` | Opt-in loopback-only Brave runner: fresh profile phase 1, restart phase 2, cleanup |

## Run

```sh
node examples/wallet_browser/build_wasm.cjs --check --strict
node examples/wallet_browser/run_brave.cjs --opt-in
```

`build_wasm.cjs` builds with `-o:speed -lto:thin -min-link-libs`. Because
`js_wasm32` LTO drops Odin `@(export)` callbacks, it passes explicit
`--export-if-defined` linker flags for `default_context_ptr` and
`onaz_wallet_browser_{alloc,free,deliver}`, then asserts the exact exported
name set (`memory`, `_start`, `_end` plus those four) with
`WebAssembly.Module.exports`. `--check --strict` runs the vet-only check.

`run_brave.cjs` requires `--opt-in`. It creates a temporary extension and
profile, serves only the localhost report endpoint, launches `brave-browser`
headless phase 1, restarts the same profile for phase 2, and removes the
temporary directory on success or failure. No build artifact is written into
the repository.

## Checks

- Phase 1: create dummy wallet, add EVM account, lock, encode OWAL, scan for
  plaintext secret leaks, save with expected revision 0 -> committed rev 1,
  verify single-flight `Busy`, stale `Conflict` with record unchanged,
  cancellation without callback, `Too_Large`, and injected transaction abort
  leaving revision 1 intact. Inspect raw IndexedDB record keys and bytes.
- Phase 2: reload after browser restart, verify locked restore, rejected locked
  operation, wrong-password `Invalid_Password`, correct unlock and deterministic
  public EVM address rederivation.
- Runner also verifies strict transaction durability and one injected abort.

## Limitations

- The sample uses a fixed public test mnemonic and `LIGHT_KDF`; it is not a
  production wallet and must not store real funds or secrets.
- IndexedDB and browser profile persistence are engine-managed. The adapter
  bounds blob transfers and validates CAS/durability behavior, not browser disk
  retention or quota behavior.
- The WASM build excludes native test files because they import file APIs.
- `wallet_save`/`wallet_load` are excluded on JS; the sample uses
  `wallet_to_bytes`/`wallet_from_bytes` and the browser storage adapter.
