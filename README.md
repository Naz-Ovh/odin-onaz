# Onaz

This directory is the root of the `onaz` Odin collection. Use it in place
or copy it into another project. Keep the directory structure so sibling
imports resolve. The application chooses the packages it uses.

## Try the native UI

From this directory on a Linux Wayland desktop, run:

```sh
just playground
just playground text-field
just playground select
just playground toggle
just playground radio
just playground slider
just playground separator
just playground context-menu
just playground tooltip
just playground button-group
just playground container
just playground card
just playground group-box
just playground grid
just playground tabs
just playground split-pane
just playground icon-button
just playground image
just playground center
just playground stack
just playground toast
just playground list
just playground table
just playground dialog
just playground spinner
just playground file-picker
just playground text-area
just playground color-picker
just playground --list
```

The [playground](playground/README.md) uses the same primitives as an app.
Change properties, try Tab and Space, switch between light and dark,
then reset the example. The window host is separate from the library:
applications using `onaz:ui` do not import the inspector.

## Use from another project

Save this as `main.odin` in an empty directory.

```odin
package main

import "onaz:gfx/canvas"

main :: proc() {
	pixels: [64]u32
	c := canvas.canvas_make(pixels[:], 8, 8, 8)
	dirty: [4]canvas.Rect
	d: canvas.Damage
	assert(canvas.damage_init(&d, dirty[:], 8, 8) == .None)
	assert(canvas.damage_add(&d, {2, 2, 4, 4}) == .None)
	for r in canvas.damage_rects(&d) {
		canvas.fill_rect(&c, r, canvas.rgba(20, 80, 200, 255))
	}
	assert(pixels[0] == 0 && pixels[18] != 0)
}
```

Run `odin run . -collection:onaz=/path/to/odin-onaz/lib` from that directory.
All library packages live under [lib/](lib/), so external projects pass
`-collection:onaz=<path>/lib`. Only applications using [js](lib/js/README.md)
need to prepare its native archive on Linux. Platform support varies by package.

## Package index

| Area | Packages |
| --- | --- |
| Interface | [ui](lib/ui/) lays out, handles input and paints primitives into caller-owned pixels. [ui/theme](lib/ui/theme/) supplies light and dark defaults. [ui/motion](lib/ui/motion/) provides easing curves and transition times. [ui/overlay](lib/ui/overlay/) provides action menus, selection lists, popovers and modal prompts. [ui/tooltip](lib/ui/tooltip/) provides hover/focus tooltips. [ui/toast](lib/ui/toast/) provides transient notification bubbles. [ui/dialog](lib/ui/dialog/) provides centred dialog frames around caller-filled content; virtualized lists and tables live in `ui`. [ui/color_picker](lib/ui/color_picker/) provides an HSV picker (hue wheel, saturation/value triangle, alpha bar, hex/RGBA readout, preset swatches). [ui/text_bridge](lib/ui/text_bridge/) bridges `ui.Text_Iface` to the real-font `gfx/text` engines. |
| Jobs | [task](lib/task/) runs bounded batches on the calling thread and delivers results, progress and cancellation. [task/work_pool](lib/task/work_pool/) runs blocking work on threads that start when needed and end when idle. [task/async](lib/task/async/README.md) provides `async`, `await`, `thread` and `sleep` for light tasks that use no thread while they wait. [task/stack](lib/task/stack/) provides the task switch and the reusable, shrinking stacks below it. |
| Drawing and windows | [ui/app](lib/ui/app/) provides an opt-in multi-window runner (`run`/`step`) and standalone clock, event translation, and draw-in-place frame helpers (`Frame_Target`). [gfx/canvas](lib/gfx/canvas/) draws shapes, images and icons and tracks redraw regions. [gfx/display_list](lib/gfx/display_list/) records drawing commands, diffs them against the last frame and paints only changed rectangles. [gfx/image](lib/gfx/image/) decodes PNG/JPEG bytes into canvas pixels and makes area-average Fit/Cover thumbnails. [gfx/text](lib/gfx/text/) groups text runs and provides Linux shaping. [platform](lib/platform/) tracks frame ownership. [platform/preferences](lib/platform/preferences/) reads the system's reduced-motion setting. |
| Desktop protocols | [platform/linux/wayland](lib/platform/linux/wayland/), [platform/linux/dbus](lib/platform/linux/dbus/) and [platform/linux/xkb](lib/platform/linux/xkb/) handle display, bus and keyboard communication. [platform/filedialog](lib/platform/filedialog/) provides native file/folder pickers (portal, COM, AppKit) behind one async handle. |
| Web | [ono](lib/ono/README.md) provides HTTP application routing and middleware; its [router](lib/ono/router/README.md) compiles route patterns. |
| Networking | [net/loop](lib/net/loop/) (single-owner readiness loop with exact timers and posts from other threads), [net/jsonrpc](lib/net/jsonrpc/) (JSON-RPC 2.0 client/transports over `njson`), [net/http](lib/net/http/), [net/http/multipart](lib/net/http/multipart/) (SIMD zero-copy `multipart/form-data` parser & writer), [net/http/upstream](lib/net/http/upstream/) (HTTP/1.1 client on one `net/loop` with kept connections and streamed answers), [net/sse](lib/net/sse/) (WHATWG Server-Sent Events parser, encoder, and HTTP streaming client), [net/smtp](lib/net/smtp/) (mailer client + MIME + sans-I/O & `net/loop` SMTP server), [net/mcp](lib/net/mcp/) (Model Context Protocol 2025-03-26 client & server), [net/ws](lib/net/ws/) (RFC 6455 WebSocket client), [net/dial](lib/net/dial/), [crypto/tls12](lib/crypto/tls12/) and [net/portmap](lib/net/portmap/) provide HTTP, multipart, SSE, SMTP, MCP, WebSocket, connection setup, TLS fallback and port mapping. |
| Crypto | [crypto/tls](lib/crypto/tls/) provides a sans-I/O TLS 1.3 client core. [crypto/tls12](lib/crypto/tls12/) provides TLS 1.2 client support as a fallback. [crypto/jwt](lib/crypto/jwt/) provides zero-alloc 12-algorithm JWT sign/verify and JWKS. [crypto/totp](lib/crypto/totp/) provides zero-alloc RFC 4226/6238 HOTP/TOTP and `otpauth://` URIs. [crypto/oauth2](lib/crypto/oauth2/) provides sans-I/O OAuth 2.0 + PKCE S256 and HTTP token client. [crypto/secp256k1](lib/crypto/secp256k1/) binds Bitcoin Core’s `libsecp256k1` v0.8.0 (signing, recovery, BIP-32 tweaks, ECDH). [crypto/bip39](lib/crypto/bip39/) provides pure-Odin BIP-39 mnemonics and seeds. [crypto/bip32](lib/crypto/bip32/) derives BIP-32/BIP-44 HD keys (xprv/xpub). [crypto/slip10](lib/crypto/slip10/) derives SLIP-0010 Ed25519 HD keys (Solana, Sui). [crypto/ripemd160](lib/crypto/ripemd160/) provides RIPEMD-160 and HASH160. [crypto/vault](lib/crypto/vault/) stores keys encrypted at rest (Web3 Keystore v3 with scrypt/pbkdf2, Argon2id + XChaCha20-Poly1305 vault blobs, crash-safe files). |
| Blockchain | [chain/evm/types](lib/chain/evm/types/) (primitives & units), [chain/evm/tx](lib/chain/evm/tx/) (EIP-2718/155/2930/1559/7702 envelopes & signing), [chain/evm/abi](lib/chain/evm/abi/) (Solidity ABI, events, reverts, JSON ABI), and [chain/evm/eip712](lib/chain/evm/eip712/) (EIP-191 & EIP-712 hashing) under [chain](lib/chain/). |
| BitTorrent | [bittorrent/bencode](lib/bittorrent/bencode/), [bittorrent/tracker](lib/bittorrent/tracker/) and [bittorrent/dht](lib/bittorrent/dht/) handle metadata and peer discovery. |
| Downloads | [download/detect](lib/download/detect/), [download/detect/youtube](lib/download/detect/youtube/), [download/detect/youtube/jsdecipher](lib/download/detect/youtube/jsdecipher/) and [download/mux](lib/download/mux/) and [download/thumbnail](lib/download/thumbnail/) identify, resolve, package media and cache site thumbnails. |
| Packaging | [pack](lib/pack/) exposes one unified `Config` (`run_linux`, `run_windows`, `run_bash`, `run_pwsh`) that collects files/folders/icons automatically, over reusable lower-level subpackages: [pack/core](lib/pack/core/) (archives, hashes, compression, manifests), [pack/squashfs](lib/pack/squashfs/) (SquashFS v4.0), [pack/linux](lib/pack/linux/) (`.deb`, `.rpm`, `.pkg.tar.zst`, `.tar.zst`/`.tar.gz`, `.run`, `.AppImage`, `install.sh`), [pack/windows](lib/pack/windows/) (`.msi` + PowerShell 7 `install.ps1`), and [pack/setup_ui](lib/pack/setup_ui/) (customizable setup window). |
| Encoding | [encoding/dotenv](lib/encoding/dotenv/) (sans-I/O `.env` parser, expander, emitter, and safe OS file/env loader), [encoding/toml](lib/encoding/toml/) (TOML 1.1 parser, DOM, emitter, builder, editor), [encoding/yaml](lib/encoding/yaml/) (YAML 1.2 Core Schema parser, DOM, emitter), and [encoding/rlp](lib/encoding/rlp/) (canonical Ethereum RLP encoder/decoder), [encoding/base58](lib/encoding/base58/) (Base58/Base58Check), [encoding/bcs](lib/encoding/bcs/) (Sui/Aptos BCS), [encoding/protobuf](lib/encoding/protobuf/) (proto3 wire format) under [encoding](lib/encoding/). |
| Text | [text/unicode_norm](lib/text/unicode_norm/) provides Unicode 17.0 NFC/NFD/NFKC/NFKD normalisation from build-time generated tables ([tools/unicode_norm_gen](tools/unicode_norm_gen/)). [text/markdown](lib/text/markdown/) provides a SIMD zero-copy CommonMark/GFM pull parser with HTML and ANSI terminal renderers. [text/glob](lib/text/glob/) provides a Russ Cox linear-time `**` glob matcher, indexed `Glob_Set`, and `.gitignore` engine. [text/html_template](lib/text/html_template/) provides safe precompiled HTML templates with place checks, URL filtering, script JSON escaping, layouts and fast allocation-free rendering. |
| IDs | [id/nuuid](lib/id/nuuid/) (pure-Odin RFC 9562 UUID v4/v5/v7/v8, formatting and parsing), [id/ulid](lib/id/ulid/) (Crockford Base32 ULID core and monotonic generation), [id/nanoid](lib/id/nanoid/) (zero-alloc NanoID with default and custom alphabets). |
| Media & Data | [nimage/webp](lib/nimage/webp/) (pure-Odin WASM-safe VP8L/VP8 WebP decoder & lossless encoder), [nimage/ico](lib/nimage/ico/) (ICO/CUR DIB+PNG codec), [db/redis](lib/db/redis/) (sans-I/O SIMD RESP2/RESP3 + blocking/loop drivers & pool). |
| SDKs | [sdk/openai](lib/sdk/openai/) (OpenAI-compatible Chat/Responses/SSE/files), [sdk/anthropic](lib/sdk/anthropic/) (Messages + SSE), [sdk/gemini](lib/sdk/gemini/) (Gemini REST + SSE), [sdk/github](lib/sdk/github/) (REST/GraphQL/App JWT/webhooks), [sdk/s3](lib/sdk/s3/) (zero-alloc AWS SigV4 + S3/R2/MinIO), [sdk/telegram](lib/sdk/telegram/) (Bot API + polling/webhooks/multipart), [sdk/discord](lib/sdk/discord/) (REST/webhooks/Ed25519/Gateway WS). |
| Tools | [tools/abigen](tools/abigen/) generates typed Odin wrappers (calls, events, custom errors) from Solidity ABI JSON at build time; [tools/bench_encoding](tools/bench_encoding/) benchmarks the encoders; [tools/bench_id](tools/bench_id/) benchmarks the ID packages; [tools/bench_valo](tools/bench_valo/) benchmarks `valo` primitives, single-pass JSON/KV parsing, and OS-thread batch scaling; [tools/bench_ui](tools/bench_ui/) benchmarks `onaz:ui` build, real-font scenes, canvas fills, memory, checksums and `-against` comparison; [tools/ensip15_gen](tools/ensip15_gen/) generates the ENSIP-15 name-normalisation tables for chain/evm/ens. |
| Utilities | [valo](lib/valo/) (zero-reflection Valibot-style pipe validation, single-pass streaming JSON/KV parsing over `njson.Cursor`, and benchmark-gated OS-thread batch driver, plus [valo/schema_export](lib/valo/schema_export/) for JSON Schema from the same rules), [clio](lib/clio/) (zero-alloc CLI lexer, subcommand/struct parser, help & shell completions), [cron](lib/cron/) (zero-alloc bitmask cron parser & O(1) scheduler), [ratelimit](lib/ratelimit/) (zero-alloc GCRA, lock-free `Atomic_Gcra`, `Token_Bucket`, and bounded `Keyed_Limiter`), [log](lib/log/), [download/batch](lib/download/batch/), [i18n](lib/i18n/) and [js](lib/js/) provide validation, CLI parsing, cron scheduling, rate limiting, logging, URL expansion, translation and JavaScript execution. |

## Development

Each package has one responsibility. It can use Odin's built-ins, stable
`vendor:` packages and its siblings via `onaz:`. Application code belongs
in the consuming project. Callers control memory and handle errors.

From the Onaz repository root, run `odin test lib/gfx/canvas -collection:onaz=lib`
for the drawing example and tests. Run `odin test lib/gfx/text -collection:onaz=lib`
to test a package that imports canvas.
Live network tests require explicit opt-in.

## Gate: `just check` / `just test` / `just check-cross` / `just check-wasm`

On a fresh clone, run `just native-libs` first. It fetches the pinned C
sources of the native bindings and builds their archives, which `just test`
needs to link. It needs a C compiler and network access on the first run.

From this directory, `just check`, `just test` and
`just check-cross` cover **every** package in the collection.
Discovery is automatic (any directory holding `.odin` files;
tests run only where `*_test.odin` exists; programs are checked
without `-no-entry-point`, libraries with it) and lives in the
Odin tool [tools/gate](tools/gate/main.odin), so the recipes run
identically on Linux, macOS and Windows (pwsh). `check-cross`
checks every package for `windows_amd64` and `darwin_arm64`.

`just check-wasm` type-checks the named WASM-safe pure packages
(the crypto, encoding, EVM, Solana and Sui core packages listed in
[tools/gate](tools/gate/main.odin)) for `js_wasm32` with
`-no-entry-point`, the same vet flags and all `*_test.odin` files
excluded through the compiler's `-overlay` (tests import
`core:testing` -> `core:os`, which is unsupported on js/wasm).
File helpers such as `yaml.unmarshal_file` and
`toml.unmarshal_file` are excluded from js builds with
`#+build !js` and remain available on native targets.

For daily work, test only the package you changed:
`odin test lib/<package> -collection:onaz=lib`, with
`-define:ODIN_TEST_NAMES=<package>.<test>` for single tests.

`just test-changed` tests the packages that changed
since their tests last passed, plus every package that imports them. The
first run tests everything. `just test-changed --list` shows the packages
without testing them. The Odin tool
[tools/test_changed](tools/test_changed/main.odin) keeps its record in
`build/test-changed.record`; deleting it is safe. It cannot see changes
outside the repository, such as fonts or installed programs, so run the full
`just test` before a release.

Daily commands (the playground, the tools, `just test` and
`just test-changed`) reuse finished programs from `.odin-cache` in the
repository root, so unchanged work runs without compiling again. The
examples build without the cache. Odin does not notice a changed C library, so `just
native-libs` clears that folder after building the archives; delete
`.odin-cache` yourself after rebuilding a C library another way. Deleting
`.odin-cache` at any time is safe, and the tools trim the oldest folders
down to 512 MiB whenever it grows past 1 GiB.

Temporary files of the `just` commands go to `build/.tmp/`; deleting that
folder is safe when nothing is running.

The platform live-compositor smoke tests
(`platform.test_linux_window_compositor_smoke` and siblings) need
a focused Wayland desktop; they self-skip when `WAYLAND_DISPLAY`
is unset. On a machine with a display but no focused desktop,
skip them explicitly without weakening the tests:

```sh
ONAZ_SKIP_COMPOSITOR_SMOKE=1 just test   # Linux/macOS
```

```powershell
$env:ONAZ_SKIP_COMPOSITOR_SMOKE = "1"; just test   # Windows
```

With that set, the gate runs the `platform` tests with
`WAYLAND_DISPLAY` removed from the child environment, so the
smoke tests take their normal no-compositor skip path.
