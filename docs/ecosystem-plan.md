# Ecosystem plan: HTTP/Auth primitives, Media, Redis, Mail, SDKs, CLI and AI tooling

Status: active overnight build on branch `feat/ecosystem`. Updated 2026-12-17.

## Core rules

- **Research first, beat C/Rust:** Before building each package, research the fastest, lowest-RAM reference architecture in any language (C/Rust/Go), adopt the winning data-oriented design in idiomatic Odin, and verify with release (`-o:speed`) benchmarks beating C/Rust/stdlib baselines on hot paths.
- **Sans-I/O core + thin drivers:** Protocol parsers, signers, encoders, and codecs stay I/O-free, zero-copy/bounded-memory, and offline-testable.
- **Collision-free naming:** Prefix any package that collides with Odin `core:` with `n` (`njson`, `nimage`, `nhttp`).
- **WASM-safe where pure:** Keep OS/network helpers behind `#+build !js` and register pure packages in `WASM_PKGS`.
- **Lean SDKs with escape hatches:** Cover the stable core endpoints with typed structs + raw `request(...)` escape hatch.
- **Done bar:** Strict vet flags, cross-checks (`windows_amd64`, `darwin_arm64`, `js_wasm32` where pure), leak-free tests (`-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`), benchmarks, and concise `README.md`.

## Completed foundation

- `encoding/njson` — high-speed pure-Odin JSON engine
- `encoding/dotenv` — sans-I/O `.env` parser, expander, emitter, OS loader
- `net/sse` — WHATWG §9.2.6 sans-I/O SSE parser/encoder + `onaz:net/http` client

---

## Wave 1 — HTTP, Auth, JSON-RPC (njson) & CLI (`clio`)

1. `net/http/multipart` — SIMD-scanned zero-copy sans-I/O `multipart/form-data` streaming parser & encoder.
2. `crypto/jwt` — Zero-allocation stack-buffer JWT sign/verify (`HS256/384/512`, `EdDSA`, `ES256`, `RS256`), `njson.Cursor` claim inspection, JWKS.
3. `crypto/totp` — Pure-Odin RFC 4226 HOTP & RFC 6238 TOTP (`SHA1/256/512`), constant-time verify, `otpauth://` URI parser/builder.
4. `crypto/oauth2` — Sans-I/O OAuth 2.0 + PKCE (`S256`) URL/state builders + thin `onaz:net/http` token exchange & refresh client.
5. `net/jsonrpc` (`njson` upgrade) — Replace `core:encoding/json` with zero-DOM `onaz:encoding/njson` `Cursor` parsing and SIMD-accelerated writing + benchmark.
6. `clio` — Zero-allocation imperative + declarative CLI parser (`lexopt`/`getargs`-speed core + `clap`/`cobra` subcommands, auto-help, `dotenv`/env fallback, shell completions).

## Wave 2 — Media (`nimage`), Redis & Mailer (`net/smtp`)

7. `nimage/webp` — Pure-Odin WebP decoder (VP8L lossless + VP8 lossy + VP8X/alpha) & encoder, SIMD hot loops, benchmarked vs `libwebp` / Rust `image-webp`.
8. `nimage/ico` — Pure-Odin ICO/CUR (& PNG-inside-ICO) decoder & encoder, benchmarked vs Rust `ico`.
9. `db/redis` — Pure-Odin Redis/Valkey RESP2/RESP3 sans-I/O core + `net/loop` async & `core:net` blocking drivers + pool + pipelining/pub-sub/streams.
10. `net/smtp` — Pure-Odin SMTP mailer client (STARTTLS/TLS, AUTH PLAIN/LOGIN, MIME + attachments via `multipart`) AND sans-I/O + `net/loop` SMTP server.

## Wave 3 — MCP, S3, OpenAI, GitHub & Cron

11. `net/mcp` — Model Context Protocol client & server (stdio + Streamable HTTP/`net/sse`, `net/jsonrpc` + `njson`).
12. `sdk/s3` — S3-compatible object storage + pure-Odin AWS SigV4 signer (AWS S3, R2, B2, MinIO, Spaces).
13. `sdk/openai` — OpenAI-compatible SDK (`base_url` configurable → OpenAI, OpenRouter, Groq, DeepSeek, Ollama, vLLM, xAI; sync + `net/sse` streaming + tools + files/audio).
14. `sdk/github` — GitHub REST + GraphQL SDK (PAT & App JWT auth, Repos, Issues, PRs, Releases + uploads, Actions, pagination, raw escape hatch).
15. `cron` — Pure sans-I/O bitmask 5-field cron parser & `next_after` scheduler (O(1) bitset jumps, WASM-safe).

## Wave 4 — Gemini, Anthropic, Telegram, Discord & Markdown

16. `sdk/gemini` — Google Gemini SDK (sync + `net/sse` streaming + tools + structured output + raw escape hatch).
17. `sdk/anthropic` — Anthropic Messages SDK (sync + `net/sse` streaming + tool use + prompt caching + raw escape hatch).
18. `sdk/telegram` — Telegram Bot API SDK (long polling + webhook update parser + `multipart` media uploads + inline keyboards).
19. `sdk/discord` — Discord REST + Gateway (`net/ws`) + Ed25519 interaction verification + webhooks/embeds.
20. `text/markdown` — Pure-Odin high-speed CommonMark parser + HTML & ANSI terminal renderers (benchmarked vs `cmark` / Rust `pulldown-cmark`).
