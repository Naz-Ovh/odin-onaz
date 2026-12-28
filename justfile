# Onaz playground launcher (packages/onaz/playground).
# Run from packages/onaz:  just playground [component]
# and:  just playground --snapshot /tmp/shot.ppm button
# Only -collection:onaz=lib is used; nothing from the FDM root.
#
# just check / just test / just check-cross scope: every package in
# this collection, discovered at run time by tools/gate (any dir
# with .odin files; test only where *_test.odin exists; programs
# without -no-entry-point, libraries with it). The discovery and
# command running live in that Odin tool, so the recipes below are
# identical on Linux, macOS and Windows (pwsh) with no shell-only
# syntax. Set ONAZ_SKIP_COMPOSITOR_SMOKE=1 to run the platform
# tests without WAYLAND_DISPLAY in the child environment, skipping
# the live-compositor smoke tests on machines without a focused
# desktop (see README.md).

# PowerShell 7.4+ required on Windows: -CommandWithArgs is what
# makes just positional arguments reach recipes at all (upstream
# just docs); plain -Command does not deliver them to $args.
set windows-shell := ["pwsh", "-NoLogo", "-NoProfile", "-CommandWithArgs"]

exe_suffix := if os() == "windows" { ".exe" } else { "" }
bin := "onaz-playground" + exe_suffix
demo_bin := "onaz-setup-demo" + exe_suffix
onaz_bin := "onaz" + exe_suffix
# Reuse the last build when nothing changed (.odin-cache). Odin misses changed
# C libraries, so native-libs clears it. Not for benchmarks, release builds or
# pack/setup installers: those stay fresh.
cached := "-internal-cached"
# Temporary files of every recipe go to build/.tmp; Windows keeps its own folder.
export TMPDIR := if os() == "windows" { env("TEMP", "") } else { `mkdir -p build/.tmp && cd build/.tmp && pwd` }
vet := "-vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors"

# List recipes
default:
    @just --list --unsorted

# [positional-arguments] forwards argv literally as $@ (Unix).
# On Windows, -CommandWithArgs puts the recipe name plus args in
# $args, so the recipe below drops $args[0] and splats the rest:
# elements are data, never evaluated as code, on both shells.
# (Embedded double quotes cannot occur in Windows file names.)
# Build and run the playground (default component: button)
[linux]
[positional-arguments]
playground *args: build-playground
    ./{{ bin }} "$@"

[macos]
[positional-arguments]
playground *args: build-playground
    ./{{ bin }} "$@"

[windows]
[positional-arguments]
playground *args: build-playground
    $pgArgs = if ($args.Count -gt 1) { @($args[1..($args.Count - 1)]) } else { @() }; ./{{ bin }} @pgArgs

# Build the playground executable into packages/onaz/
build-playground:
    odin build playground -collection:onaz=lib {{ cached }} -thread-count:6 -out:{{ bin }}

# Examples: build from source, start, and print the log. Ctrl+C stops.
# Another port: just chat 9000

# Chat rooms: open it in two browser windows
[group('examples')]
chat port="8081": (_example "realtime/chat" port)

# Shared game space
[group('examples')]
game port="8082": (_example "realtime/game" port)

# Shared whiteboard
[group('examples')]
whiteboard port="8083": (_example "realtime/whiteboard" port)

# Live prices
[group('examples')]
prices port="8084": (_example "realtime/prices" port)

# Live questions and answers
[group('examples')]
questions port="8085": (_example "realtime/questions" port)

# Notifications for one user
[group('examples')]
notifications port="8086": (_example "realtime/notifications" port)

# REST and Server-Sent Events with SQLite; args: --port N, --loops N, --api-key KEY
[group('examples')]
ono-demo *args="--port 8087": (_example "ono_demo" args)

# REST over several databases, with built-in mock servers for PostgreSQL and MySQL
[group('examples')]
db-api *args="--mock-net --port 8088": (_example "db_api" args)

# EVM library as WASM: build it and serve the page; open the printed address (needs node)
[group('examples')]
evm-browser:
    node examples/evm_browser/build_wasm.cjs --strict --out:"{{ TMPDIR }}/evm_browser.wasm"
    node examples/evm_browser/fixture_server.cjs --wasm "{{ TMPDIR }}/evm_browser.wasm"

# Wallet in the browser, run in a headless Brave (needs node and brave-browser)
[group('examples')]
wallet-browser:
    node examples/wallet_browser/run_brave.cjs --opt-in

# Wallet recovery in the browser, run in a headless Brave (needs node and brave-browser)
[group('examples')]
wallet-recovery:
    node examples/wallet_browser/recovery/run_brave.cjs --opt-in

# Passkeys in the browser, run in a headless Brave (needs node and brave-browser)
[group('examples')]
webauthn-browser:
    node examples/webauthn_browser/run_brave.cjs --opt-in

_example name args:
    odin run examples/{{ name }} -collection:onaz=lib {{ cached }} -out:"{{ TMPDIR }}/{{ file_name(name) }}{{ exe_suffix }}" -- {{ args }}

# Build and run the reusable pack/setup_ui demo (--dark, --installed, --fail)
[linux]
[positional-arguments]
setup-demo *args: build-setup-demo
    ./{{ demo_bin }} "$@"

[macos]
[positional-arguments]
setup-demo *args: build-setup-demo
    ./{{ demo_bin }} "$@"

[windows]
[positional-arguments]
setup-demo *args: build-setup-demo
    $pgArgs = if ($args.Count -gt 1) { @($args[1..($args.Count - 1)]) } else { @() }; ./{{ demo_bin }} @pgArgs

# Build the reusable pack/setup_ui demo executable into packages/onaz/
build-setup-demo:
    odin build tools/setup_demo -collection:onaz=lib {{ cached }} -thread-count:6 -out:{{ demo_bin }}

# Build and run the onaz documentation CLI
[linux]
[positional-arguments]
onaz *args: build-onaz
    ./{{ onaz_bin }} "$@"

[macos]
[positional-arguments]
onaz *args: build-onaz
    ./{{ onaz_bin }} "$@"

[windows]
[positional-arguments]
onaz *args: build-onaz
    $pgArgs = if ($args.Count -gt 1) { @($args[1..($args.Count - 1)]) } else { @() }; ./{{ onaz_bin }} @pgArgs

# Build the onaz CLI binary into the repo root
build-onaz:
    odin build tools/onaz -collection:onaz=lib {{ cached }} -thread-count:6 -out:{{ onaz_bin }}

# Validate the canonical YAML documentation catalog
docs-validate: build-onaz
    ./{{ onaz_bin }} docs validate
    ./{{ onaz_bin }} docs check-examples
    ./{{ onaz_bin }} docs check-symbols

# Compile every package's AI guide example
docs-check-examples: build-onaz
    ./{{ onaz_bin }} docs check-examples

# Regenerate embedded docs, rebuild the CLI, and export website/LLM data
docs-gen: build-onaz
    ./{{ onaz_bin }} docs codegen
    just build-onaz
    ./{{ onaz_bin }} docs export --site-dir docs/website/static

# Run the documentation website dev server
docs-dev:
    cd docs/website && bun run dev

# Regenerate docs data and build the documentation website
docs-build: docs-gen
    cd docs/website && bun run build

# Type-check the website and check the finished build for dead links
docs-check:
    cd docs/website && bun run check && bun run scripts/check-site.ts

# Type-check every package in the collection (host OS only)
check:
    odin run tools/gate -collection:onaz=lib {{ cached }} -- check

# Type-check every package for Windows and macOS (arm64)
check-cross:
    odin run tools/gate -collection:onaz=lib {{ cached }} -- check-cross

# Type-check the WASM-safe pure packages for js_wasm32 (test files excluded)
check-wasm:
    odin run tools/gate -collection:onaz=lib {{ cached }} -- check-wasm

# Run every package's tests (only packages with *_test.odin).
# ONAZ_SKIP_COMPOSITOR_SMOKE=1 just test skips the platform
# live-compositor smoke tests (README.md).
test:
    odin run tools/gate -collection:onaz=lib {{ cached }} -- test

# Test only packages changed since their tests last passed, plus the
# packages that import them. --list shows them without testing.
test-changed *args:
    odin run tools/test_changed -collection:onaz=lib {{ cached }} -- {{ args }}

# tools/native_libs; args: all|js|secp256k1 (default all).
# Fetch the pinned C sources and build the native archives
[linux]
[positional-arguments]
native-libs *args:
    odin run tools/native_libs -collection:onaz=lib -- "$@"

[macos]
[positional-arguments]
native-libs *args:
    odin run tools/native_libs -collection:onaz=lib -- "$@"

[windows]
[positional-arguments]
native-libs *args:
    $pgArgs = if ($args.Count -gt 1) { @($args[1..($args.Count - 1)]) } else { @() }; odin run tools/native_libs -collection:onaz=lib -- @pgArgs

# Build the QuickJS-ng static archive for this OS (lib/js/README.md).
# On Windows this runs build_lib.ps1 (cl or clang-cl + /MD /O2);
# on Linux/macOS it runs build_lib.sh (cc). Set ONAZ_QUICKJS_NG_DIR to the
# pinned quickjs-ng 0.17.0 checkout if vendor/quickjs-ng-0.17.0 is absent.
[windows]
js-lib:
    pwsh -NoLogo -NoProfile -File lib/js/build_lib.ps1

[linux]
js-lib:
    sh lib/js/build_lib.sh

[macos]
js-lib:
    sh lib/js/build_lib.sh

# Windows-only: build libonaz_qjs.lib here, then `just check` + the js tests.
[windows]
js-windows:
    pwsh -NoLogo -NoProfile -File lib/js/build_lib.ps1
    odin check lib/js -collection:onaz=lib -no-entry-point {{ vet }}
    odin test lib/js -collection:onaz=lib {{ cached }} {{ vet }} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true

# Cross-check the js package for Windows and macOS (check only; no archive
# is built for those targets here). Run on any host with Odin.
check-js-cross:
    odin check lib/js -collection:onaz=lib -no-entry-point -target:windows_amd64 {{ vet }}
    odin check lib/js -collection:onaz=lib -no-entry-point -target:darwin_arm64 {{ vet }}
    odin check lib/js -collection:onaz=lib -no-entry-point -target:darwin_amd64 {{ vet }}

# Build the Bitcoin Core libsecp256k1 v0.8.0 static archive for this OS
# (lib/crypto/secp256k1/README.md). Set ONAZ_SECP256K1_DIR if
# lib/crypto/secp256k1/vendor/secp256k1-0.8.0 is absent.
[windows]
secp256k1-lib:
    pwsh -NoLogo -NoProfile -File lib/crypto/secp256k1/build_lib.ps1

[linux]
secp256k1-lib:
    sh lib/crypto/secp256k1/build_lib.sh

[macos]
secp256k1-lib:
    sh lib/crypto/secp256k1/build_lib.sh

# Cross-check crypto/secp256k1 for Windows and macOS (check only; no archive
# is built for those targets here). Run on any host with Odin.
check-secp256k1-cross:
    odin check lib/crypto/secp256k1 -collection:onaz=lib -no-entry-point -target:windows_amd64 {{ vet }}
    odin check lib/crypto/secp256k1 -collection:onaz=lib -no-entry-point -target:darwin_arm64 {{ vet }}
    odin check lib/crypto/secp256k1 -collection:onaz=lib -no-entry-point -target:darwin_amd64 {{ vet }}

# Build the libsecp256k1 wasm32 object for js_wasm32 (clang + wasm-ld;
# lib/crypto/secp256k1/README.md). POSIX shell only: build_lib.ps1 has no wasm mode.
secp256k1-wasm-lib:
    sh lib/crypto/secp256k1/build_lib.sh wasm
