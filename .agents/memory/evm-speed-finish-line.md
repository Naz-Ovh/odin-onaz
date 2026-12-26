# EVM and JSON speed work: finish line (2026-12-26)
The owner asked where the work ends. It ends with these five tasks (EIP-8141, T30, added by the owner the same day):
JSON lost rows (T25), reply decoder (T19 R2), direct contract calls (T26 R2), BLAKE3 (T28 R2), frame transactions (T30).
Each gets at most one fix round. A row that still loses to a rival is reported as a loss, not chased.
Then: `just check`, `just check-wasm`, full `just test`, browser suites, final speed runs on a quiet PC, `docs/benchmarks.md`, report.

## Continued by the owner, 2026-12-26 05:06 (night shift)
- Committed: T28 BLAKE3, T30 frame transactions, T26 contract calls, T19 network replies (`853020d`).
- Small tasks running, briefs in `/tmp/opencode/evm-run/night/`: J1 (garbage in lists), J2 (big JSON not slower), N1 (learn the node's field order); next J3 (32 KB stack buffer).
- T25 R3 source is parked in `~/.local/state/orchestrator/odin-onaz-20261225-1723/T25_R3_parked/` (`NOTES.md`).
- Owner asked for more night work. Added from the parked list, each cut into small tasks:
  H1 Hedera, U1 Sui, S1 Solana on `njson`; G1 to G3 `abigen` direct calls (encode, dynamic, decode); E1 replies read once; C1 to C4 cleanup (T20).

## Owner decisions, 2026-12-26 05:20
- JSON memory: the default stays at zero kept memory. Remembering type layouts is an opt-in API with memory owned by the caller.
- Quantum-safe TLS (T29): build it, OFF by default ("the world is not post-quantum focused yet").
- AI and chat clients: keep connections open by default, with an idle limit and a switch.
- AI guides: yes. The YAML docs are the main docs: write them properly, and their folder may be reorganized so an LLM understands it better.
- Trade-offs: low-level API, no memory trade-off at all. High-level API, at most 1%.
  A bigger gain for a small trade-off is not merged: it goes to `.agents/memory/owner-review.md` for the owner.

- After that: the full checks, the final speed runs, `docs/benchmarks.md`, the report.

## Night shift rules (owner, 2026-12-26)
- Heavy jobs go through `/tmp/opencode/evm-run/heavy.sh`: one at a time, only on a calm PC, stopped after 10 minutes. `watchdog.sh` stops stuck leftovers of our workers.
- Updates for the owner: `/tmp/opencode/evm-run/discord.sh "<text>"`. The address is private, outside the repository; never write it into a file here.

## Task size (owner, 2026-12-26)
Workers are small models: give one small task with one outcome and one check, verify it, then give the next.
Never a multi-row or multi-goal brief that runs for hours (T25 R3 was that mistake).
Never interrupt, re-scope or kill commands of a worker that is running. Let it finish and report; a smaller size applies to the NEXT task.

## Later, only when the owner asks
- Replies read once instead of twice, no second copy (T19 R3; design: pull-style envelope, no callback).
- `abigen` output on the word reader and writer (T26 R3).
- Remove repeated and dead code (T20).
- Solana, Sui, Hedera on `njson` (T22).
- Quantum-safe outgoing TLS (T29).
- AI guides per package; connection reuse by default in the AI and chat clients.

## Finished, 2026-12-26
All items above are on `main` (`e735954` to `91ee61b`), nothing is pushed. Results: `docs/benchmarks.md`.
Platform and browser state: `docs/feature/evm-native-wasm-parity.md`. Open decisions for the owner: [owner-review.md](owner-review.md).
"Later, only when the owner asks" above is done as well, except the parked async Redis TLS.

## Assembly (owner, 2026-12-26)
- Keccak assembly is written by us as an Odin `asm` template, not taken from CRYPTOGAMS: no FFI, no outside code, no license note.
- Tiny assembly is inlined. Big assembly lives once in one normal procedure that everybody calls.
- Code that nobody calls must not reach the binary: no `@(export)`, no `@(require)`, no global tables that keep it alive.
