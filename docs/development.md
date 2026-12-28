# Developing Onaz

Each package has one responsibility. It can use Odin's built-ins, stable
`vendor:` packages and its siblings via `onaz:`. Application code belongs
in the consuming project. Callers control memory and handle errors.

From the Onaz repository root, run `odin test lib/gfx/canvas -collection:onaz=lib`
for the drawing example and tests. Run `odin test lib/gfx/text -collection:onaz=lib`
to test a package that imports canvas.
Live network tests require explicit opt-in.

## Playground

On a Linux Wayland desktop, `just playground` opens the native component
inspector, and `just playground --list` prints every component. See the
[playground guide](../playground/README.md).

## Gate: `just check` / `just test` / `just check-cross` / `just check-wasm`

On a fresh clone, run `just native-libs` first. It fetches the pinned C
sources of the native bindings and builds their archives, which `just test`
needs to link. It needs a C compiler and network access on the first run.

From the repository root, `just check`, `just test` and
`just check-cross` cover **every** package in the collection.
Discovery is automatic (any directory holding `.odin` files;
tests run only where `*_test.odin` exists; programs are checked
without `-no-entry-point`, libraries with it) and lives in the
Odin tool [tools/gate](../tools/gate/main.odin), so the recipes run
identically on Linux, macOS and Windows (pwsh). `check-cross`
checks every package for `windows_amd64` and `darwin_arm64`.

`just check-wasm` type-checks the named WASM-safe pure packages
(the crypto, encoding, EVM, Solana and Sui core packages listed in
[tools/gate](../tools/gate/main.odin)) for `js_wasm32` with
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
[tools/test_changed](../tools/test_changed/main.odin) keeps its record in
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
