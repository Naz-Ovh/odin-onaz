# Performance rule (owner, 2026-12-25)

| Code | Allowed slowdown |
| --- | --- |
| Low-level: `njson`, RLP, `jsonrpc`, crypto, hashing, network protocols, database engines, `ui`, EVM types, ABI, transactions, RPC decoding | **None (0%)** |
| Higher-level APIs: `client`, `wallet`, `wallet_calls` | Aim for 0%. At most 1% in TOTAL, never per change |

- The rule covers every change: bug fixes, safety checks, refactors and cleanups. It covers time, CPU, allocations and peak memory.
- Why: 1% per change adds up. Many small losses become a big one.
- Compare with a fixed reference commit, not only the previous commit. Move the reference only when nothing got slower.
- Never remove a safety check to win speed. Win the time back elsewhere in the same path, or ask the owner.
- Noise is not an excuse. Use paired, interleaved runs and exact instruction counts. "Not proven" is not a pass.
- If no benchmark covers the changed code, add one before the change. T12 (`85edc44`) was accepted under a wrong 1% allowance, and its type parser got an extra scan that no benchmark covered.
- When unsure which level applies, use 0%.
