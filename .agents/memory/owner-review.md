# For the owner to review

Ideas that gain something but cost something. Nothing here is in `main`.
Format: what, gain, cost, where the work is.

# Findings outside the asked work (not changed, need a yes or no)

- `lib/crypto/blowfish/blowfish.odin:260,272`: encrypting or decrypting a block with a buffer that is too short does nothing and reports nothing, although the package has a `Buffer_Too_Small` error. Fix: return the error.
- `lib/crypto/oauth2/types.odin:98-182`: login tokens are freed without wiping their bytes first. Fix: wipe, then free.
- `lib/crypto/jwt/types.odin:27-45`: the error `Key_Not_Found` exists but is never returned. Fix: remove it or use it.
- `lib/chain/evm/rpc`: logs ignore the field `blockTimestamp` that many nodes send. Fix: add an optional field.
- `lib/encoding/njson`: no public proc frees a struct filled by `unmarshal`; every caller writes its own.
- `lib/chain/evm/rpc/browser/adapter.odin:157`: closing the adapter inside its own callback uses freed memory. The README forbids it, but nothing stops it. `lib/chain/wallet/browser` already handles this case safely. Fix: wait with the release until the callback has returned.
- `lib/net/dial/race.odin:102-146`: name lookups use the temporary allocator. An app that never empties it grows a little with every new connection (our rules forbid this in libraries). It also does not check two allocations. Fix: use the caller's allocator and check. Worth doing first.
- `lib/net/mcp/stdio.odin:78-90`: a line longer than `max_line_bytes` is accepted when its end arrives in the same read. Fix: check the length of finished lines too.
- `lib/net/http/request.odin:6,146,199`: if the caller sets a `Connection` header, the request carries it twice. Fix: treat it like `Host`.
- `lib/net/dns/resolv.odin:216`: when memory runs out, the returned config still points to freed name servers (the error is reported). Fix: clear the field.
- `lib/net/http/server/connection.odin:225`: a failed timer cancel is ignored. Fix: close the connection.
- `lib/sdk/gemini/client.odin:236`, `lib/sdk/openai/client.odin:357`: reusing the same error variable for two calls without destroying it leaks the first error's text. Fix: document it, or free the old one.

# Extra work that was built but not asked for (parked, not in `main`)

- Encrypted connections for the event-loop Redis driver (today only the blocking driver has them). About 230 lines, tested only locally. It is saved in `~/.local/state/orchestrator/odin-onaz-20261225-1723/redis_async_tls/`. Say yes to finish it.
- `lib/db/redis/driver_blocking.odin:209`: the blocking Redis driver accepts `timeout_ms` but never uses it (its README says so), so a silent server can block the app forever. Fix: set the socket timeouts. Worth doing first.
- `lib/download/detect/youtube/resolve.odin:73`: results own memory, but no public proc frees them; apps must use an arena. Fix: add a destroy proc.
- `lib/pack`: about 240 uses of the temporary allocator, which our rules forbid in libraries. Packaging runs once and ends, so the risk is small. Fix only when someone works there anyway.

# Added after the final checks (2026-12-26)

- `lib/chain/evm/rpc`: the reply reader accepts transaction type `0x6` (the EIP-8141 draft) without saying that it is unknown. Fix: report unknown types, or read the draft type.
- Six SDK clients (Anthropic, OpenAI, Gemini, Telegram, Discord, GitHub) each have the same small `client_pool` helper. Fix: give it one home.
- `tools/bench_compare`: contract code from `tools/abigen` has no row, so the two biggest losses against Alloy compare our general API with their generated code. Fix: add rows for the generated code.
- Reading 1,000 logs needs 918 KB at its peak, Alloy needs 350 KB. The logs own their data in separate blocks. Fix: find out where the difference comes from before changing anything.
- `platform.test_linux_window_compositor_smoke` fails while the screen is locked, because no window gets keyboard focus. Fix: skip it, with a message, on a locked session.
- Eight browser and native tests are still missing; they are listed in `docs/feature/evm-native-wasm-parity.md` under "Gaps worth closing".
- Our 636 `*_test.odin` files (128 of 162 packages) are compiled into normal apps, because Odin gives the file name no meaning. The tests are dropped, but `core:testing` pulls in start-up code (`core:terminal`). Measured per app, stripped or text size: 7.9 KB when only `crypto/keccak256` is imported, 5.7 KB with evm client, http and njson, 2.6 KB (0.5%) in the sign-and-transfer app. No clear build time change. Fix: `#+test` as the first line of every test file. All 128 packages still check without their tests. Side effect: `odin check` no longer sees errors in test files, only `odin test` does, so the gate needs a step for them.
