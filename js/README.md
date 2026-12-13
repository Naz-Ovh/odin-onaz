# js (QuickJS-ng)

Sandboxed QuickJS-ng 0.17.0 engine for Odin: one runtime and one global context
per `Engine`, ECMAScript globals only (no `std`/`os` modules, files, network or
timers), with heap, stack and wall-clock limits. Import it from any project with

    import "onaz:js"

built with `-collection:onaz=<path to the copied packages directory>` — the
collection root is the Onaz checkout. After building the archive, run

    odin test <path>/odin-onaz/js -collection:onaz=<path>/odin-onaz

## Building the C archive (Linux)

On Linux the package links `lib/libonaz_qjs.a` next to the Odin sources. That
generated archive is not shipped in a copied tree with a stamp, so build it once
per copy (and after changing the QuickJS source or `c/shim.c`):

    sh <path>/odin-onaz/js/build_lib.sh

The script needs only a POSIX shell, a C compiler (`cc`, override with a single
program path in `CC`), `ar` and optionally `ranlib`. It never downloads anything
and adds no dependencies. It compiles the pinned quickjs-ng 0.17.0 sources
(`quickjs.c`, `dtoa.c`, `libregexp.c`, `libunicode.c`) plus `c/shim.c` at `-O2`
with C11, `QUICKJS_NG_BUILD` and `_GNU_SOURCE`.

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
`lib/libonaz_qjs.a` and `lib/.libonaz_qjs.source`.

All paths (source directory, this package, `CC`, intermediate objects) are
quoted, so directories containing spaces work.

## Platform limits

- **Linux:** fully supported; `QJS_SUPPORTED` is true and `engine_create` runs
  QuickJS from the archive above.
- **Windows and macOS:** no archive build is provided yet. The package still
  type-checks against the stubs in `ffi_stub.odin`: `QJS_SUPPORTED` is false and
  `engine_create` returns `Js_Error.Unsupported` without touching C. Do not reuse
  a Linux `libonaz_qjs.a` on another OS.

## API

See `engine.odin`: `config_default`, `engine_create` / `engine_destroy`,
`engine_eval` / `engine_eval_string`, `engine_call`,
`engine_set_global_string`, `engine_run_jobs`, `engine_compile` /
`engine_eval_bytecode`, `engine_gc`, `engine_memory_usage`, limits and cancel
handling. Strings and byte slices returned by eval/call/compile are owned by the
caller (free with the allocator they were created with); last-error message and
stack belong to the engine until the next run or destroy.
