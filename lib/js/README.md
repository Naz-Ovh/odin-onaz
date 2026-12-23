# js (QuickJS-ng)

Sandboxed QuickJS-ng 0.17.0 engine for Odin: one runtime and one global context
per `Engine`, ECMAScript globals only (no `std`/`os` modules, files, network or
timers), with heap, stack and wall-clock limits, typed values, and host
callbacks JS can call. Import it from any project with

    import "onaz:js"

built with `-collection:onaz=<path to the copied packages directory>` — the
collection root is the Onaz checkout. After building the archive, run

    odin test <path>/odin-onaz/js -collection:onaz=<path>/odin-onaz

## Building the C archive

The archive (`lib/libonaz_qjs.a` on POSIX, `lib/libonaz_qjs.lib` on Windows)
next to the Odin sources is generated, not shipped, so build it once per copy
(and after changing the QuickJS source or `c/shim.c`).

`just native-libs js`, run from the Onaz root, fetches the pinned source into
`lib/js/vendor/` when you have none, then runs the build script below
(`just native-libs` does the same for every native archive). The scripts
themselves never download.

### Linux and macOS (build_lib.sh)

    sh <path>/odin-onaz/js/build_lib.sh

(or `just js-lib` from the Onaz root). The script needs only a POSIX shell, a
C compiler (`cc`, override with a single program path in `CC`), `ar` and
optionally `ranlib`. It never downloads anything and adds no dependencies. It
compiles the pinned quickjs-ng 0.17.0 sources (`quickjs.c`, `dtoa.c`,
`libregexp.c`, `libunicode.c`) plus `c/shim.c` at `-O2` with C11,
`QUICKJS_NG_BUILD`, `-fPIC` and `_GNU_SOURCE` (Linux; on macOS clang drops the
GNU extensions the same command still compiles cleanly).

### Pointing at the QuickJS source

Set `ONAZ_QUICKJS_NG_DIR` to an existing quickjs-ng 0.17.0 directory containing
`quickjs.c` (for example a checkout of the pinned commit in
[quickjs-ng](https://github.com/quickjs-ng/quickjs/tree/6d46d07d04041b40f4f49eaa7fdebe44c314c699),
or a host app's fetched copy). `QUICKJS_NG_DIR` is accepted as a
fallback when the first variable is unset or empty. A relative path resolves against the working
directory the script is run from:

    ONAZ_QUICKJS_NG_DIR="/path with spaces/quickjs-ng-0.17.0" sh js/build_lib.sh

When neither variable is set, the script looks inside this package:

    js/vendor/quickjs-ng-0.17.0/

Drop a pinned quickjs-ng 0.17.0 tree there (`js/vendor/` is git-ignored) for a
standalone Onaz checkout. If it is missing too, the script stops with an error
naming both options. A host app may instead set `ONAZ_QUICKJS_NG_DIR` from its
own build (for example its justfile pointing at its fetched copy), so existing
host builds keep working unchanged. Other QuickJS versions are not validated
beyond the required files being present; the shim targets the 0.17.0 API.

### Freshness and switching sources

A successful build writes the canonical source path to
`lib/.libonaz_qjs.source` next to the archive. A later run reuses the archive
only when that stamp matches the selected source directory and no source,
`quickjs.h`, the shim or the script is newer than the archive. Pointing the
variable at a different directory therefore always rebuilds, even if the new
sources are older than the archive — an archive built from one path is never
reused for another. To force a rebuild from the same source, delete
`lib/libonaz_qjs.a` (or `.lib`) and `lib/.libonaz_qjs.source`.

All paths (source directory, this package, `CC`, intermediate objects) are
quoted, so directories containing spaces work.

### Windows (build_lib.ps1)

Windows is what FDM ships first, so the same pinned sources build to
`lib/libonaz_qjs.lib` with the MSVC toolchain Odin already needs:

    pwsh js/build_lib.ps1
    just js-windows        # build + odin check + odin test (see below)

`build_lib.ps1` mirrors `build_lib.sh`: same source selection
(`ONAZ_QUICKJS_NG_DIR`, then `QUICKJS_NG_DIR`, then
`js/vendor/quickjs-ng-0.17.0`), same freshness stamp, never downloads.

Owner runbook (exact commands a Windows owner runs once):

1. Install Odin (dev-2026-12+), `just`, and Visual Studio Build Tools 2022
   with the "Desktop development with C++" workload (provides `cl.exe` and
   `lib.exe`). `clang-cl` + `llvm-lib` from LLVM also work if `cl` is absent.
2. Open "Developer PowerShell for VS 2022" (so `cl`/`lib` are on `PATH`) or
   plain PowerShell with the build tools on `PATH`.
3. Fetch the pinned QuickJS-ng 0.17.0 tree (commit
   `6d46d07d04041b40f4f49eaa7fdebe44c314c699` above) anywhere, e.g.
   `C:\src\quickjs-ng-0.17.0`, or drop it at `js/vendor/quickjs-ng-0.17.0/`.
4. From the Onaz checkout root:

       $env:ONAZ_QUICKJS_NG_DIR = "C:\src\quickjs-ng-0.17.0"
       pwsh js/build_lib.ps1

   Expected output: five `cl` compiles (quickjs, dtoa, libregexp, libunicode,
   shim) then `lib.exe` archiving; exit code 0; `js/lib/libonaz_qjs.lib` and
   `js/lib/.libonaz_qjs.source` appear. Re-running with no source change is a
   no-op (exit 0, no output). A missing compiler fails naming the exact fix
   (install Build Tools / open Developer PowerShell).
5. Verify deciphering end to end (this is the test that proves Windows works):

       odin check js -collection:onaz=. -no-entry-point
       odin test  js -collection:onaz=. -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
       odin test  download/detect/youtube/jsdecipher -collection:onaz=. -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true

   Or the one-shot recipe: `just js-windows` (build + check + js tests), then
   the jsdecipher test above. All must pass; the js tests include callback,
   typed-value, exception and leak tests that fail loudly on any refcount
   leak (`JS_FreeRuntime` asserts inside `engine_destroy`).

Flags, and why: `/O2 /MD /std:c11 /DQUICKJS_NG_BUILD
/D_CRT_SECURE_NO_WARNINGS`. `/MD` matches Odin's default dynamic CRT, so the
`.lib` links with no CRT-mismatch errors; `/D_CRT_SECURE_NO_WARNINGS` silences
MSVC's deprecation warnings for the POSIX-named CRT calls QuickJS uses under
`_WIN32`. There is no `_GNU_SOURCE` on MSVC — `quickjs.h` selects the Windows
path itself. `clang-cl` takes the same flags.

Cross-checking from Linux/macOS (no Windows archive needed):

    odin check js -collection:onaz=. -no-entry-point -target:windows_amd64
    odin check js -collection:onaz=. -no-entry-point -target:darwin_arm64
    just check-js-cross

### macOS

`build_lib.sh` on macOS builds the darwin archive with clang (`cc`); no change
needed. `ffi_darwin.odin` links `lib/libonaz_qjs.a`. Build on the target Mac
(do not reuse a Linux `.a`), then `odin test` as above. Cross-checks from
Linux: `just check-js-cross` (above).

## Platform support

- **Linux:** fully supported; `QJS_SUPPORTED` is true (`ffi_linux.odin`).
- **Windows:** supported after `build_lib.ps1`; `QJS_SUPPORTED` is true
  (`ffi_windows.odin` links `lib/libonaz_qjs.lib`). Until the owner runs the
  script, `-target:windows_amd64` still type-checks against the binding.
- **macOS:** supported after `build_lib.sh` on the Mac; `QJS_SUPPORTED` is
  true (`ffi_darwin.odin`). Cross-checks run anywhere.
- Targets with none of the three bindings use `ffi_stub.odin`:
  `QJS_SUPPORTED` is false and `engine_create` returns `Js_Error.Unsupported`
  without touching C. Never reuse one OS's archive on another.

## API

See `engine.odin`: `config_default`, `engine_create` / `engine_destroy`,
`engine_eval` / `engine_eval_string`, `engine_call`,
`engine_set_global_string`, `engine_run_jobs`, `engine_compile` /
`engine_eval_bytecode`, `engine_gc`, `engine_memory_usage`, limits and cancel
handling. Strings and byte slices returned by eval/call/compile are owned by
the caller (free with the allocator they were created with); last-error
message and stack belong to the engine until the next run or destroy.

### Typed values (`value.odin`)

A `Value` is an opaque handle into a per-context C table that owns the
duplicated JSValue, so no JSValue layout or refcount ever reaches Odin.
The zero `Value` is invalid and reads as undefined. Free with `value_free`
(or let the engine die — destroy frees the whole table, and `JS_FreeRuntime`
asserts no refcount leaked).

- Constructors: `value_new_undefined`, `value_new_null`, `value_new_bool`,
  `value_new_number`, `value_new_string`, `value_new_object`,
  `value_new_array` (all `(eng) -> (Value, Js_Error)`).
- Kind: `value_kind` (`Value_Kind`), `value_is_valid`.
- Coercing getters (JS semantics): `value_to_bool`, `value_to_number`,
  `value_to_string` (caller-owned result).
- Strict getters: `value_as_string`, `value_as_number`, `value_as_bool`
  (`.Invalid_Argument` on the wrong kind, no coercion).
- Properties: `value_get_prop` / `value_set_prop`,
  `value_get_index` / `value_set_index` (new owned `Value` out; throwing
  getters/setters return `.Exception` with the message in the engine's
  last-error slots).
- `value_length`, `engine_set_global_value`, `engine_eval_value` (completion
  value as a `Value` without `String` coercion).

Exceptions from property access land exactly like eval exceptions:
`engine_last_error_message` / `engine_last_error_stack`.

### Host callbacks (`callback.odin`)

JS can call registered Odin procs:

    engine_set_global_function(eng, "addn", add_numbers, user_ptr, arity)

`add_numbers` is a `Host_Proc`:

    Host_Proc :: proc "odin" (eng: ^Engine, args: []Value, user: rawptr) -> Host_Result

QuickJS enters through a C closure trampoline (`c/shim.c`); the Odin dispatch
restores the context, converts arguments to typed `Value`s (owned by the
dispatch — the proc must not free them), calls the proc, and converts the
`Host_Result` back. Build results with `return_undefined`, `return_null`,
`return_bool`, `return_number`, `return_string`, `return_value`,
`return_throw` (throw the string) and `return_throw_type` (throw a
`TypeError`). A returned `Value` handle must belong to the calling engine.
`return_string` bytes are borrowed until the dispatch copies them after the
proc returns — do not `defer` free a temp string inside the proc.
Registration records are owned by the engine and freed in `engine_destroy`.
The proc runs on the driving thread inside a JS run and must not re-enter
the same engine.
