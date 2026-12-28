[![Onaz: fast, low-RAM packages for Odin](docs/assets/banner.svg)](https://onaz.naz.ovh)

[![Documentation](https://img.shields.io/badge/docs-onaz.naz.ovh-00884b)](https://onaz.naz.ovh)
[![Version](https://img.shields.io/github/v/tag/naz-ovh/odin-onaz?label=version&color=00884b)](https://onaz.naz.ovh)
[![Odin dev-2026-12 or newer](https://img.shields.io/badge/Odin-dev--2026--12%2B-00884b)](https://onaz.naz.ovh)
[![Linux, Windows and macOS](https://img.shields.io/badge/platforms-Linux%20%7C%20Windows%20%7C%20macOS-00884b)](https://onaz.naz.ovh)
[![zlib license](https://img.shields.io/badge/license-zlib-00884b)](https://onaz.naz.ovh)

Onaz is a collection of 141 Odin packages for building desktop apps, web
servers, command-line tools and more. It covers user interfaces, networking,
databases, encoding, cryptography, blockchain and packaging.

- **Take only what you need.** Import one package or many. Onaz is not a
  framework.
- **You own the memory.** Packages use the buffers and allocators you give them.
- **Built for speed and low RAM.** Protocol and parser cores do no I/O of their
  own, and idle programs wait for events instead of polling.
- **Native on each system.** No GTK, Qt, SDL, Electron or WebView.

## Quick start

You need [Odin](https://odin-lang.org/docs/install/) `dev-2026-12` or newer, and Git.

**1. Create a project and get Onaz**

```sh
mkdir hello && cd hello
git clone --depth 1 --branch v0.1.0 https://github.com/naz-ovh/odin-onaz.git onaz
```

`--branch v0.1.0` gets that release, not the latest commit.

**2. Save this as `main.odin`**

```odin
package main

import "core:fmt"
import "onaz:id/nuuid"
import version "onaz:version"

main :: proc() {
	buf: [nuuid.CANONICAL_LEN]u8
	id, err := nuuid.format_into(nuuid.new_v4(), buf[:])
	if err != nil {
		fmt.eprintln("could not format the UUID:", err)
		return
	}
	fmt.println("Onaz", version.current())
	fmt.println("New ID:", id)
}
```

**3. Run it**

```sh
odin run . -collection:onaz=onaz/lib
```

It prints the Onaz version and a new random UUID.

**4. Add another package**

Pick one from the list below and import it the same way, for example
`import "onaz:encoding/njson"`.

For more, read the [full quickstart](https://onaz.naz.ovh/docs/quickstart) on the website.

## Packages

Open an area to see its packages. Each package name links to its source.

<details>
<summary><b>User Interface</b> (9)</summary>

| Package | What it does | Docs |
| --- | --- | --- |
| [`onaz:ui`](lib/ui/) | Portable immediate-style primitives over a retained tree, with caller-owned storage. | [Docs](https://onaz.naz.ovh/ui/docs/reference/ui) |
| [`onaz:ui/theme`](lib/ui/theme/) | Portable colour and metric tokens for the headless UI core with built-in light and dark defaults. | [Docs](https://onaz.naz.ovh/ui/docs/reference/ui/theme) |
| [`onaz:ui/motion`](lib/ui/motion/) | Easing curves and transition times for onaz:ui. | [Docs](https://onaz.naz.ovh/ui/docs/reference/ui/motion) |
| [`onaz:ui/text_bridge`](lib/ui/text_bridge/) | Real-font ui.Text_Iface over onaz:gfx/text. | [Docs](https://onaz.naz.ovh/ui/docs/reference/ui/text_bridge) |
| [`onaz:ui/overlay`](lib/ui/overlay/) | Portable in-window menus, selects, popovers, and modal popups for UI hosts. | [Docs](https://onaz.naz.ovh/ui/docs/reference/ui/overlay) |
| [`onaz:ui/tooltip`](lib/ui/tooltip/) | Portable hover and focus tooltips with timer-driven visibility and edge-aware placement. | [Docs](https://onaz.naz.ovh/ui/docs/reference/ui/tooltip) |
| [`onaz:ui/toast`](lib/ui/toast/) | Portable transient notification bubbles with action and dismiss buttons. | [Docs](https://onaz.naz.ovh/ui/docs/reference/ui/toast) |
| [`onaz:ui/dialog`](lib/ui/dialog/) | Portable centred dialog frames with title bar, optional modal backdrop, and footer buttons. | [Docs](https://onaz.naz.ovh/ui/docs/reference/ui/dialog) |
| [`onaz:ui/color_picker`](lib/ui/color_picker/) | Portable HSV color picker with hue wheel, SV triangle, alpha bar, readouts, and presets. | [Docs](https://onaz.naz.ovh/ui/docs/reference/ui/color_picker) |

</details>

<details>
<summary><b>Application, Graphics, and Platform</b> (14)</summary>

| Package | What it does | Docs |
| --- | --- | --- |
| [`onaz:ui/app`](lib/ui/app/) | Opt-in multi-window application runner with clock, event translation, and draw-in-place frame helpers. | [Docs](https://onaz.naz.ovh/ui/docs/reference/ui/app) |
| [`onaz:gfx/canvas`](lib/gfx/canvas/) | Premultiplied-ARGB software canvas with shapes, paths, strokes, gradients, blending, and damage tracking. | [Docs](https://onaz.naz.ovh/docs/reference/gfx/canvas) |
| [`onaz:gfx/display_list`](lib/gfx/display_list/) | Retained drawing commands for onaz:gfx/canvas with exact change tracking. | [Docs](https://onaz.naz.ovh/docs/reference/gfx/display_list) |
| [`onaz:gfx/image`](lib/gfx/image/) | Decodes PNG and JPEG bytes into canvas pixels and builds area-average thumbnails. | [Docs](https://onaz.naz.ovh/docs/reference/gfx/image) |
| [`onaz:nimage/webp`](lib/nimage/webp/) | Pure-Odin, WASM-safe WebP still decoder (VP8L lossless, VP8 lossy, VP8X+ALPH) and lossless RGBA encoder. | [Docs](https://onaz.naz.ovh/docs/reference/nimage/webp) |
| [`onaz:nimage/ico`](lib/nimage/ico/) | Pure-Odin, WASM-safe Windows ICO and CUR container codec with DIB and embedded PNG entries. | [Docs](https://onaz.naz.ovh/docs/reference/nimage/ico) |
| [`onaz:gfx/text`](lib/gfx/text/) | Text run grouping, bidi resolution, paragraph layout, shaping, hit testing, and rasterization. | [Docs](https://onaz.naz.ovh/docs/reference/gfx/text) |
| [`onaz:platform`](lib/platform/) | Portable window, event, clipboard, and frame-buffer ownership layer with native Linux, Windows, and macOS backends. | [Docs](https://onaz.naz.ovh/docs/reference/platform) |
| [`onaz:platform/a11y`](lib/platform/a11y/) | Bridges UI accessibility snapshots to Windows UI Automation, Linux AT-SPI2, and macOS NSAccessibility. | [Docs](https://onaz.naz.ovh/docs/reference/platform/a11y) |
| [`onaz:platform/filedialog`](lib/platform/filedialog/) | Native folder, open-file, and save-as dialogs behind one async handle and result pair. | [Docs](https://onaz.naz.ovh/docs/reference/platform/filedialog) |
| [`onaz:platform/preferences`](lib/platform/preferences/) | Reads the desktop accessibility preferences and follows their changes. | [Docs](https://onaz.naz.ovh/docs/reference/platform/preferences) |
| [`onaz:platform/linux/wayland`](lib/platform/linux/wayland/) | Pure-Odin Wayland client wire protocol and Linux socket connection without libwayland. | [Docs](https://onaz.naz.ovh/docs/reference/platform/linux/wayland) |
| [`onaz:platform/linux/dbus`](lib/platform/linux/dbus/) | Pure-Odin D-Bus wire codec, session/system bus connection, and client/server layer without libdbus. | [Docs](https://onaz.naz.ovh/docs/reference/platform/linux/dbus) |
| [`onaz:platform/linux/xkb`](lib/platform/linux/xkb/) | Lazy libxkbcommon wrapper for keymap, key translation, modifiers, layouts, and compose sequences. | [Docs](https://onaz.naz.ovh/docs/reference/platform/linux/xkb) |

</details>

<details>
<summary><b>Web &amp; Validation</b> (8)</summary>

| Package | What it does | Docs |
| --- | --- | --- |
| [`onaz:ono`](lib/ono/) | Embedded HTTP framework with typed App(State)/Ctx(State) handlers, trie router, middleware, extractors, static files, streaming and SSE. | [Docs](https://onaz.naz.ovh/ono/docs/reference/ono) |
| [`onaz:ono/router`](lib/ono/router/) | Compiled route patterns used by `onaz:ono`. | [Docs](lib/ono/router/README.md) |
| [`onaz:ono/middleware`](lib/ono/middleware/) | The built-in middleware of onaz:ono: one settings struct for each, given to use, group or a route. | [Docs](https://onaz.naz.ovh/ono/docs/reference/ono/middleware) |
| [`onaz:ono/realtime`](lib/ono/realtime/) | Typed WebSocket events, topics with history, messages to one user, presence, and spaces with their own state. | [Docs](https://onaz.naz.ovh/ono/docs/reference/ono/realtime) |
| [`onaz:ono/middleware/redis_store`](lib/ono/middleware/redis_store/) | Keeps sessions and idempotency keys in Redis or Valkey, with connections that never block a loop. | [Docs](https://onaz.naz.ovh/ono/docs/reference/ono/middleware/redis_store) |
| [`onaz:valo`](lib/valo/) | Zero-reflection Valibot-style pipe validation, single-pass streaming JSON/KV parsing, and OS-thread multicore batch validation. | [Docs](https://onaz.naz.ovh/valo/docs/reference/valo) |
| [`onaz:valo/schema_export`](lib/valo/schema_export/) | JSON Schema from the same rules that validate your data. | [Docs](lib/valo/schema_export/README.md) |
| [`onaz:ratelimit`](lib/ratelimit/) | Integer-nanosecond GCRA, lock-free atomic GCRA, lazy-refill token bucket and bounded keyed limiter. | [Docs](https://onaz.naz.ovh/docs/reference/ratelimit) |

</details>

<details>
<summary><b>Networking</b> (18)</summary>

| Package | What it does | Docs |
| --- | --- | --- |
| [`onaz:net/loop`](lib/net/loop/) | Single-owner TCP readiness loop with Linux epoll, Windows IOCP/AFD, and macOS kqueue backends. | [Docs](https://onaz.naz.ovh/docs/reference/net/loop) |
| [`onaz:net/dial`](lib/net/dial/) | Timed non-blocking TCP connect with per-attempt and overall deadlines plus RFC 8305 Happy Eyeballs racing. | [Docs](https://onaz.naz.ovh/docs/reference/net/dial) |
| [`onaz:net/dns`](lib/net/dns/) | Sans-I/O DNS resolver state machine plus a blocking resolver and resolver configuration. | [Docs](https://onaz.naz.ovh/docs/reference/net/dns) |
| [`onaz:net/http`](lib/net/http/) | Reusable HTTP/1.1 client with high-level helpers, streaming bodies, uploads, pools, cookies, proxies, and TLS 1.3/1.2. | [Docs](https://onaz.naz.ovh/docs/reference/net/http) |
| [`onaz:net/http/parse`](lib/net/http/parse/) | Pure zero-copy, zero-allocation HTTP/1.x head parser and in-place chunked decoder. | [Docs](https://onaz.naz.ovh/docs/reference/net/http/parse) |
| [`onaz:net/http/server`](lib/net/http/server/) | HTTP/1.1 server on the readiness loop with streaming bodies, routing, sendfile, and upgrades. | [Docs](https://onaz.naz.ovh/docs/reference/net/http/server) |
| [`onaz:net/http/upstream`](lib/net/http/upstream/) | HTTP/1.1 client on one `net/loop` with kept connections and streamed answers. | [Docs](lib/net/http/upstream/README.md) |
| [`onaz:net/http/multipart`](lib/net/http/multipart/) | Sans-I/O RFC 7578 multipart/form-data streaming parser, one-shot DOM parser and CRLF writer with SIMD boundary scanning. | [Docs](https://onaz.naz.ovh/docs/reference/net/http/multipart) |
| [`onaz:net/ws`](lib/net/ws/) | Pure-Odin RFC 6455 WebSocket client for ws:// and wss:// URLs with blocking send and receive. | [Docs](https://onaz.naz.ovh/docs/reference/net/ws) |
| [`onaz:net/ws/codec`](lib/net/ws/codec/) | Pure RFC 6455 and RFC 7692 WebSocket codec with no I/O for clients and servers. | [Docs](https://onaz.naz.ovh/docs/reference/net/ws/codec) |
| [`onaz:net/sse`](lib/net/sse/) | WHATWG Server-Sent Events sans-I/O parser and encoder plus a blocking streaming HTTP client. | [Docs](https://onaz.naz.ovh/docs/reference/net/sse) |
| [`onaz:net/ws/server`](lib/net/ws/server/) | Async WebSocket server and client on the readiness loop with pub/sub and backpressure. | [Docs](https://onaz.naz.ovh/docs/reference/net/ws/server) |
| [`onaz:net/jsonrpc`](lib/net/jsonrpc/) | Chain-independent JSON-RPC 2.0 request building, response parsing, transports, and subscriptions. | [Docs](https://onaz.naz.ovh/docs/reference/net/jsonrpc) |
| [`onaz:net/mcp`](lib/net/mcp/) | Model Context Protocol 2025-03-26 server registry, stdio framing and blocking Streamable HTTP client. | [Docs](https://onaz.naz.ovh/docs/reference/net/mcp) |
| [`onaz:net/smtp`](lib/net/smtp/) | Pure-Odin SMTP mailer client, RFC 5322 MIME builder, sans-I/O protocol core and loop server. | [Docs](https://onaz.naz.ovh/docs/reference/net/smtp) |
| [`onaz:net/ssh`](lib/net/ssh/) | Pure-Odin SSH with a sans-I/O transport, keys, auth, channels, agent codec, and blocking/async drivers. | [Docs](https://onaz.naz.ovh/docs/reference/net/ssh) |
| [`onaz:net/sftp`](lib/net/sftp/) | Sans-I/O SFTP version 3 client and server engine with SSH and loop drivers and high-tier transfers. | [Docs](https://onaz.naz.ovh/docs/reference/net/sftp) |
| [`onaz:net/portmap`](lib/net/portmap/) | Router port mapping with PCP, NAT-PMP, and UPnP IGD clients and lease renewal scheduling. | [Docs](https://onaz.naz.ovh/docs/reference/net/portmap) |

</details>

<details>
<summary><b>Databases</b> (6)</summary>

| Package | What it does | Docs |
| --- | --- | --- |
| [`onaz:db`](lib/db/) | Thin shared SQL layer dispatching over PostgreSQL, MySQL, SQLite, and Turso drivers. | [Docs](https://onaz.naz.ovh/docs/reference/db) |
| [`onaz:db/sqlite`](lib/db/sqlite/) | Pure-Odin SQLite port with a sans-I/O storage stack, SQL compiler, VDBE, writable pager, and high-tier API. | [Docs](https://onaz.naz.ovh/docs/reference/db/sqlite) |
| [`onaz:db/turso`](lib/db/turso/) | Pure-Odin Turso SQLite-compatible engine with completion IO, WAL, pager, B-trees, query execution, and struct scanning. | [Docs](https://onaz.naz.ovh/docs/reference/db/turso) |
| [`onaz:db/postgres`](lib/db/postgres/) | Pure-Odin sans-I/O PostgreSQL 18+ client with blocking and loop drivers, SCRAM/TLS, pooling, and scanning. | [Docs](https://onaz.naz.ovh/docs/reference/db/postgres) |
| [`onaz:db/mysql`](lib/db/mysql/) | Pure-Odin MySQL and MariaDB wire client with blocking and loop drivers, TLS, compression, transactions, and scanning. | [Docs](https://onaz.naz.ovh/docs/reference/db/mysql) |
| [`onaz:db/redis`](lib/db/redis/) | Sans-I/O SIMD RESP2/RESP3 client with blocking and net/loop drivers, pipelining, pub/sub, transactions and fixed-slot pool. | [Docs](https://onaz.naz.ovh/docs/reference/db/redis) |

</details>

<details>
<summary><b>Encoding and Compression</b> (10)</summary>

| Package | What it does | Docs |
| --- | --- | --- |
| [`onaz:encoding/njson`](lib/encoding/njson/) | Pure-Odin RFC 8259 JSON with a SIMD scanner, zero-allocation Cursor, 16-byte flat DOM, and direct struct marshal/unmarshal. | [Docs](https://onaz.naz.ovh/docs/reference/encoding/njson) |
| [`onaz:encoding/yaml`](lib/encoding/yaml/) | Pure-Odin YAML 1.2 Core Schema parser, flat DOM, emitter, event formatter, JSON converter, editor, and marshal/unmarshal. | [Docs](https://onaz.naz.ovh/docs/reference/encoding/yaml) |
| [`onaz:encoding/toml`](lib/encoding/toml/) | Pure-Odin TOML 1.1 parser, arena-backed DOM, canonical TOML/JSON emitters, Builder, format-preserving scalar editor, and marshal/unmarshal. | [Docs](https://onaz.naz.ovh/docs/reference/encoding/toml) |
| [`onaz:encoding/dotenv`](lib/encoding/dotenv/) | Sans-I/O .env parser, variable expander, canonical emitter, and native file/environment loader. | [Docs](https://onaz.naz.ovh/docs/reference/encoding/dotenv) |
| [`onaz:encoding/codec`](lib/encoding/codec/) | Shared reflection, struct-tag, nullable, numeric narrowing, map-entry, hook, and error-path helpers for format codecs. | [Docs](https://onaz.naz.ovh/docs/reference/encoding/codec) |
| [`onaz:encoding/protobuf`](lib/encoding/protobuf/) | Pure-Odin Protocol Buffers proto3 wire-format codec with low-level and reflection tiers. | [Docs](https://onaz.naz.ovh/docs/reference/encoding/protobuf) |
| [`onaz:encoding/rlp`](lib/encoding/rlp/) | Fast zero-dependency Ethereum RLP encoder and strict canonical decoder. | [Docs](https://onaz.naz.ovh/docs/reference/encoding/rlp) |
| [`onaz:encoding/base58`](lib/encoding/base58/) | Pure-Odin Bitcoin-alphabet Base58 and Base58Check codec with allocation-free buffer variants. | [Docs](https://onaz.naz.ovh/docs/reference/encoding/base58) |
| [`onaz:encoding/bcs`](lib/encoding/bcs/) | Pure-Odin Binary Canonical Serialization codec for Sui and Aptos. | [Docs](https://onaz.naz.ovh/docs/reference/encoding/bcs) |
| [`onaz:compress/zstd`](lib/compress/zstd/) | Pure-Odin Zstandard RFC 8878 decoder and encoder with reusable state, streaming APIs, dictionaries and frame inspection. | [Docs](https://onaz.naz.ovh/docs/reference/compress/zstd) |

</details>

<details>
<summary><b>Cryptography &amp; Auth</b> (16)</summary>

| Package | What it does | Docs |
| --- | --- | --- |
| [`onaz:crypto/tls`](lib/crypto/tls/) | Pure-Odin, sans-I/O TLS 1.3 client core over core:crypto. | [Docs](https://onaz.naz.ovh/docs/reference/crypto/tls) |
| [`onaz:crypto/tls12`](lib/crypto/tls12/) | Pure-Odin TLS 1.2 client for servers that refuse TLS 1.3, with optional session resumption cache. | [Docs](https://onaz.naz.ovh/docs/reference/crypto/tls12) |
| [`onaz:crypto/jwt`](lib/crypto/jwt/) | Pure-Odin, WASM-safe JWT/JWS signing and verification over 12 algorithms plus JWKS parsing and key conversion. | [Docs](https://onaz.naz.ovh/docs/reference/crypto/jwt) |
| [`onaz:crypto/totp`](lib/crypto/totp/) | Pure-Odin RFC 4226 HOTP and RFC 6238 TOTP with constant-time verification, Base32 helpers and otpauth:// URIs. | [Docs](https://onaz.naz.ovh/docs/reference/crypto/totp) |
| [`onaz:crypto/oauth2`](lib/crypto/oauth2/) | Pure-Odin OAuth 2.0 authorization code, PKCE S256, device flow and token revocation with a thin net/http client driver. | [Docs](https://onaz.naz.ovh/docs/reference/crypto/oauth2) |
| [`onaz:crypto/secp256k1`](lib/crypto/secp256k1/) | Odin binding over Bitcoin Core libsecp256k1 v0.8.0 for ECDSA, recovery, BIP-32 tweaks, and ECDH. | [Docs](https://onaz.naz.ovh/docs/reference/crypto/secp256k1) |
| [`onaz:crypto/bip39`](lib/crypto/bip39/) | Pure-Odin BIP-39 English mnemonics and PBKDF2 seed derivation with Unicode NFKD normalization. | [Docs](https://onaz.naz.ovh/docs/reference/crypto/bip39) |
| [`onaz:crypto/bip32`](lib/crypto/bip32/) | BIP-32 hierarchical deterministic keys with BIP-44 paths and Base58Check xprv/xpub serialization. | [Docs](https://onaz.naz.ovh/docs/reference/crypto/bip32) |
| [`onaz:crypto/slip10`](lib/crypto/slip10/) | SLIP-0010 Ed25519 hierarchical deterministic key derivation for Solana and Sui accounts. | [Docs](https://onaz.naz.ovh/docs/reference/crypto/slip10) |
| [`onaz:crypto/ripemd160`](lib/crypto/ripemd160/) | Pure-Odin RIPEMD-160 and HASH160 hash implementation with streaming context. | [Docs](https://onaz.naz.ovh/docs/reference/crypto/ripemd160) |
| [`onaz:crypto/blowfish`](lib/crypto/blowfish/) | Pure-Odin Blowfish and Eksblowfish cipher for bcrypt_pbkdf. | [Docs](https://onaz.naz.ovh/docs/reference/crypto/blowfish) |
| [`onaz:crypto/bcrypt_pbkdf`](lib/crypto/bcrypt_pbkdf/) | Pure-Odin OpenSSH bcrypt_pbkdf key derivation built on Blowfish. | [Docs](https://onaz.naz.ovh/docs/reference/crypto/bcrypt_pbkdf) |
| [`onaz:crypto/vault`](lib/crypto/vault/) | Encrypted key storage with Web3 Keystore v3 JSON and Argon2id + XChaCha20-Poly1305 binary vaults. | [Docs](https://onaz.naz.ovh/docs/reference/crypto/vault) |
| [`onaz:crypto/blake3`](lib/crypto/blake3/) | Pure-Odin BLAKE3 with one-shot, keyed, derive-key, streaming and seekable XOF APIs. | [Docs](https://onaz.naz.ovh/docs/reference/crypto/blake3) |
| [`onaz:crypto/keccak256`](lib/crypto/keccak256/) | Pure-Odin Ethereum Keccak-256 with streaming state that wipes on final. | [Docs](https://onaz.naz.ovh/docs/reference/crypto/keccak256) |
| [`onaz:crypto/webauthn`](lib/crypto/webauthn/) | Pinned-trust WebAuthn ES256 assertion verification and none-attested registration verification. | [Docs](https://onaz.naz.ovh/docs/reference/crypto/webauthn) |

</details>

<details>
<summary><b>Blockchain and Wallets</b> (22)</summary>

| Package | What it does | Docs |
| --- | --- | --- |
| [`onaz:chain/evm/types`](lib/chain/evm/types/) | Zero-dependency stack-allocated EVM primitives for U256, I256, addresses, hashes, signatures, Keccak-256, and units. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/evm/types) |
| [`onaz:chain/evm/tx`](lib/chain/evm/tx/) | Ethereum transaction envelopes, EIP-2718 encoding, signing hashes, secp256k1 signing, and sender recovery. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/evm/tx) |
| [`onaz:chain/evm/frame_tx`](lib/chain/evm/frame_tx/) | Experimental draft EIP-8141 frame transaction codec, validation, gas and proof helpers. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/evm/frame_tx) |
| [`onaz:chain/evm/abi`](lib/chain/evm/abi/) | Pure-Odin Solidity ABI type parsing, encoding, strict decoding, events, reverts, and JSON ABI. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/evm/abi) |
| [`onaz:chain/evm/eip712`](lib/chain/evm/eip712/) | Pure-Odin EIP-191 and EIP-712 hashing with typed-data JSON parsing. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/evm/eip712) |
| [`onaz:chain/evm/signer`](lib/chain/evm/signer/) | Local, HD-derived, and external EVM signers behind one tagged union. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/evm/signer) |
| [`onaz:chain/evm/ens`](lib/chain/evm/ens/) | ENSIP-15 normalization, namehash, DNS encoding, calldata, and forward/reverse resolution. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/evm/ens) |
| [`onaz:chain/evm/rpc`](lib/chain/evm/rpc/) | Ethereum JSON-RPC 2.0 client and transport layer typed with EVM primitives. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/evm/rpc) |
| [`onaz:chain/evm/rpc/browser`](lib/chain/evm/rpc/browser/) | Browser JS host adapters for native fetch, WebSocket and injected EIP-1193 providers on js_wasm32. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/evm/rpc/browser) |
| [`onaz:chain/evm/indexer`](lib/chain/evm/indexer/) | Sans-I/O EVM log and header indexing primitives with planner, canonical cursor and live stream. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/evm/indexer) |
| [`onaz:chain/evm/client`](lib/chain/evm/client/) | High-level EVM client composing RPC, ABI, transactions, EIP-712, signer, and standard token helpers. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/evm/client) |
| [`onaz:chain/evm/eip5792`](lib/chain/evm/eip5792/) | Sans-I/O EIP-5792 v2.0.0 wallet call codecs, atomicity policy, bounded batch registry and wallet handler. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/evm/eip5792) |
| [`onaz:chain/evm/wallet_calls`](lib/chain/evm/wallet_calls/) | Origin-bound EIP-5792 request router joining the EVM client with the EIP-5792 wallet handler. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/evm/wallet_calls) |
| [`onaz:chain/evm/siwe`](lib/chain/evm/siwe/) | EIP-4361 Sign-In with Ethereum message parsing, formatting, signing, and verification. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/evm/siwe) |
| [`onaz:chain/solana/core`](lib/chain/solana/core/) | Pure-Odin Solana keys, base58 types, messages, transactions, PDAs, and program helpers. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/solana/core) |
| [`onaz:chain/solana/rpc`](lib/chain/solana/rpc/) | Solana JSON-RPC 2.0 client with accounts, balances, blockhashes, sends, confirmation, token helpers, and subscriptions. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/solana/rpc) |
| [`onaz:chain/sui/core`](lib/chain/sui/core/) | Pure-Odin Sui keypairs, Bech32 private keys, addresses, intent signing, and BCS TransactionData. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/sui/core) |
| [`onaz:chain/sui/rpc`](lib/chain/sui/rpc/) | Sui legacy JSON-RPC 2.0 client with balances, coins, objects, transactions, dry run, and pay flow. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/sui/rpc) |
| [`onaz:chain/hedera/core`](lib/chain/hedera/core/) | Hedera keys, account IDs with HIP-15 checksums, hand-built CryptoTransfer transactions, and signing. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/hedera/core) |
| [`onaz:chain/hedera/mirror`](lib/chain/hedera/mirror/) | Read-only Hedera Mirror Node REST API client for accounts, balances, tokens, transactions, fees, and contract calls. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/hedera/mirror) |
| [`onaz:chain/wallet`](lib/chain/wallet/) | Multi-chain wallet core with locked state, account derivation, signing, and crash-safe encrypted wallet files. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/wallet) |
| [`onaz:chain/wallet/browser`](lib/chain/wallet/browser/) | js_wasm32 IndexedDB host adapter for opaque encrypted wallet blobs with revision CAS. | [Docs](https://onaz.naz.ovh/chain/docs/reference/chain/wallet/browser) |

</details>

<details>
<summary><b>SDKs</b> (7)</summary>

| Package | What it does | Docs |
| --- | --- | --- |
| [`onaz:sdk/openai`](lib/sdk/openai/) | OpenAI-compatible Chat Completions, Responses, embeddings, models, files and SSE streaming SDK. | [Docs](https://onaz.naz.ovh/docs/reference/sdk/openai) |
| [`onaz:sdk/anthropic`](lib/sdk/anthropic/) | Anthropic Messages API SDK with typed SSE streaming, tool use, prompt caching and token counting. | [Docs](https://onaz.naz.ovh/docs/reference/sdk/anthropic) |
| [`onaz:sdk/gemini`](lib/sdk/gemini/) | Google Gemini REST SDK with generateContent, SSE streaming, embeddings, tools, structured JSON and model listing. | [Docs](https://onaz.naz.ovh/docs/reference/sdk/gemini) |
| [`onaz:sdk/github`](lib/sdk/github/) | GitHub REST v3 and GraphQL SDK with Link pagination, rate limits, App JWTs, installation tokens and webhook verification. | [Docs](https://onaz.naz.ovh/docs/reference/sdk/github) |
| [`onaz:sdk/s3`](lib/sdk/s3/) | S3-compatible object storage SDK with zero-allocation AWS SigV4, CRUD, listing, multipart upload and presigning. | [Docs](https://onaz.naz.ovh/docs/reference/sdk/s3) |
| [`onaz:sdk/telegram`](lib/sdk/telegram/) | Telegram Bot API SDK with messages, inline keyboards, multipart uploads, polling, webhooks and callback answers. | [Docs](https://onaz.naz.ovh/docs/reference/sdk/telegram) |
| [`onaz:sdk/discord`](lib/sdk/discord/) | Discord v10 REST SDK with embeds, files, slash commands, webhooks, Ed25519 interactions and Gateway codec/driver. | [Docs](https://onaz.naz.ovh/docs/reference/sdk/discord) |

</details>

<details>
<summary><b>CLI, Terminal &amp; Text</b> (7)</summary>

| Package | What it does | Docs |
| --- | --- | --- |
| [`onaz:clio`](lib/clio/) | Zero-allocation CLI parser with lexer, declarative command tree, struct-tag binding, env fallback, help and completions. | [Docs](https://onaz.naz.ovh/clio/docs/reference/clio) |
| [`onaz:term`](lib/term/) | Double-buffered grapheme screen, diff renderer, sans-I/O input parser and Linux TTY driver. | [Docs](https://onaz.naz.ovh/docs/reference/term) |
| [`onaz:term/widget`](lib/term/widget/) | Sans-I/O terminal widgets, constraint layout and inline prompt state machines. | [Docs](https://onaz.naz.ovh/docs/reference/term/widget) |
| [`onaz:text/markdown`](lib/text/markdown/) | Pure-Odin CommonMark and GFM pull parser with zero-copy event slices and safe HTML/ANSI renderers. | [Docs](https://onaz.naz.ovh/docs/reference/text/markdown) |
| [`onaz:text/html_template`](lib/text/html_template/) | Safe precompiled HTML templates with layouts and allocation-free rendering. | [Docs](lib/text/html_template/README.md) |
| [`onaz:text/glob`](lib/text/glob/) | Linear-time glob matching, compiled multi-pattern Glob_Set and a .gitignore rule engine. | [Docs](https://onaz.naz.ovh/docs/reference/text/glob) |
| [`onaz:text/unicode_norm`](lib/text/unicode_norm/) | Pure-Odin Unicode 17.0 normalization with NFD, NFC, NFKD, NFKC, streaming Normalizer and low-level helpers. | [Docs](https://onaz.naz.ovh/docs/reference/text/unicode_norm) |

</details>

<details>
<summary><b>Identifiers</b> (3)</summary>

| Package | What it does | Docs |
| --- | --- | --- |
| [`onaz:id/nanoid`](lib/id/nanoid/) | Pure-Odin, WASM-safe NanoID generator with custom alphabets, caller entropy and CSPRNG pool helpers. | [Docs](https://onaz.naz.ovh/docs/reference/id/nanoid) |
| [`onaz:id/nuuid`](lib/id/nuuid/) | Pure-Odin, WASM-safe RFC 9562 UUID generation, inspection, parsing and formatting. | [Docs](https://onaz.naz.ovh/docs/reference/id/nuuid) |
| [`onaz:id/ulid`](lib/id/ulid/) | Pure-Odin, WASM-safe ULID generation, monotonic generation, parsing and Crockford Base32 formatting. | [Docs](https://onaz.naz.ovh/docs/reference/id/ulid) |

</details>

<details>
<summary><b>Utilities, Packaging, and Media Tools</b> (21)</summary>

| Package | What it does | Docs |
| --- | --- | --- |
| [`onaz:pack`](lib/pack/) | Single-config cross-platform application packager with YAML compose loading and Linux/Windows artifact runners. | [Docs](https://onaz.naz.ovh/pack/docs/reference/pack) |
| [`onaz:pack/core`](lib/pack/core/) | Low-level packaging primitives: hashes, build IDs, tar/ar/cpio writers, compression, glibc scanning, and manifests. | [Docs](https://onaz.naz.ovh/pack/docs/reference/pack/core) |
| [`onaz:pack/squashfs`](lib/pack/squashfs/) | Pure-Odin SquashFS v4.0 image writer using zlib compression. | [Docs](https://onaz.naz.ovh/pack/docs/reference/pack/squashfs) |
| [`onaz:pack/linux`](lib/pack/linux/) | App-agnostic Linux package and installer builders for deb, rpm, pacman, tarballs, run, AppImage, and install scripts. | [Docs](https://onaz.naz.ovh/pack/docs/reference/pack/linux) |
| [`onaz:pack/windows`](lib/pack/windows/) | Pure-Odin Windows Installer (.msi) builder plus PowerShell 7 install script generation. | [Docs](https://onaz.naz.ovh/pack/docs/reference/pack/windows) |
| [`onaz:pack/setup_ui`](lib/pack/setup_ui/) | Customizable two-column graphical installer wizard built on the Onaz UI stack. | [Docs](https://onaz.naz.ovh/pack/docs/reference/pack/setup_ui) |
| [`onaz:bittorrent/bencode`](lib/bittorrent/bencode/) | Strict bencode, .torrent metainfo parsing, hybrid v2 construction, and magnet links. | [Docs](https://onaz.naz.ovh/docs/reference/bittorrent/bencode) |
| [`onaz:bittorrent/tracker`](lib/bittorrent/tracker/) | HTTP(S) and UDP tracker announce/scrape with a tiered pure-state tracker manager. | [Docs](https://onaz.naz.ovh/docs/reference/bittorrent/tracker) |
| [`onaz:bittorrent/dht`](lib/bittorrent/dht/) | BEP-5 and BEP-32 IPv6 Kademlia DHT with KRPC codec, routing tables, tokens, and BEP-44 item storage. | [Docs](https://onaz.naz.ovh/docs/reference/bittorrent/dht) |
| [`onaz:download/detect`](lib/download/detect/) | Pure-Odin HLS/DASH manifest parsers and site media detection and menu builders. | [Docs](https://onaz.naz.ovh/docs/reference/download/detect) |
| [`onaz:download/detect/youtube`](lib/download/detect/youtube/) | YouTube URL parsing, Innertube resolution, itag tables, captions, and JS challenge solver scripts. | [Docs](https://onaz.naz.ovh/docs/reference/download/detect/youtube) |
| [`onaz:download/detect/youtube/jsdecipher`](lib/download/detect/youtube/jsdecipher/) | Ready-made onaz:js-backed Js_Eval_Hook for the YouTube challenge solver. | [Docs](https://onaz.naz.ovh/docs/reference/download/detect/youtube/jsdecipher) |
| [`onaz:download/mux`](lib/download/mux/) | Streaming MP4, TS, and Matroska demux/remux foundation with concatenated inputs, subtitles, and progress. | [Docs](https://onaz.naz.ovh/docs/reference/download/mux) |
| [`onaz:download/thumbnail`](lib/download/thumbnail/) | Fetches, decodes, shrinks, and caches site thumbnails for downloads. | [Docs](https://onaz.naz.ovh/docs/reference/download/thumbnail) |
| [`onaz:download/batch`](lib/download/batch/) | Pure-Odin batch download URL expansion with numeric or letter wildcards and previews. | [Docs](https://onaz.naz.ovh/docs/reference/download/batch) |
| [`onaz:cron`](lib/cron/) | Zero-allocation cron expression parser and bitmask scheduler with 5/6-field syntax and macros. | [Docs](https://onaz.naz.ovh/docs/reference/cron) |
| [`onaz:task`](lib/task/) | Run work beside your code: async and await for a result, and a job pool with progress, cancel and priorities. | [Docs](https://onaz.naz.ovh/docs/reference/task) |
| [`onaz:i18n`](lib/i18n/) | Build-time i18n runtime for packed string catalogs with fallback chains, CLDR plurals, and placeholders. | [Docs](https://onaz.naz.ovh/docs/reference/i18n) |
| [`onaz:js`](lib/js/) | Sandboxed QuickJS-ng engine with limits, typed values, bytecode, and host callbacks. | [Docs](https://onaz.naz.ovh/docs/reference/js) |
| [`onaz:log`](lib/log/) | Central rotating application log file with structured fields, multiple outputs, JSON lines, and URL redaction. | [Docs](https://onaz.naz.ovh/docs/reference/log) |
| [`onaz:version`](lib/version/) | The Onaz version your application was built with. | [Notes](docs/releasing.md) |

</details>

Some packages support only some systems, and `onaz:js` and
`onaz:crypto/secp256k1` need their C library built first with
`just native-libs`. Each package's docs give the details.

## Tools

Download these programs for Linux and Windows from
[Releases](https://github.com/naz-ovh/odin-onaz/releases).

| Tool | What it does |
| --- | --- |
| `onaz` | The Onaz manual in your terminal, offline. Try `onaz docs search json`. |
| [`abigen`](tools/abigen/README.md) | Generates typed Odin code from a Solidity ABI file. |

## Learn more

- [Documentation](https://onaz.naz.ovh)
- [Example programs](examples/)
- [Benchmarks](docs/benchmarks.md)
- [Changelog](docs/changelog/)

## Contributing

See [Developing Onaz](docs/development.md) for checks and tests, and
[Releasing Onaz](docs/releasing.md) for making a release.

## License

[zlib](LICENSE)
