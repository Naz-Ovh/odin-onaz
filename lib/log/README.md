# onaz:log

Import as `import applog "onaz:log"`: the package name stays `applog`
because Odin forbids a second `package log` next to `core:log`.

One central log file for every process: `<data dir>/logs/<file_name>`,
appended one whole line per write (O_APPEND open/append/close per line),
rotating to `<file_name>.1` past 2 MiB, plus start/exit lines and URL
redaction. The package is app-neutral: it hardcodes no app's file name,
process label or environment variable. The generic defaults are
`app.log` and the label `app`; `install_with_options` takes the file
name, the process label and, optionally, the name of an environment
variable whose `debug` value enables DEBUG from the caller. OS-agnostic
(core:os/core:log/core:time/core:sync/core:unicode/utf8 only); the caller decides stderr
mirroring because the terminal check lives outside the allowed imports here.

```odin
import applog "onaz:log"
import "core:log"

logger, state, ok := applog.install(data_dir, "worker", mirror_stderr, context.allocator)
if ok {
    context.logger = logger
    applog.write_start(state)
}
defer if ok { applog.destroy(state) }
// then anywhere, including worker threads handed this context:
log.infof("download started id=%d file=%s", id, name)
```

For an app with its own names and a debug switch, pick them explicitly:

```odin
import applog "onaz:log"
import "core:log"

logger, state, ok := applog.install_with_options(data_dir, mirror_stderr, applog.Options{
	file_name = "myapp.log",          // "" selects app.log
	process_label = "worker",         // "" selects app
	env_var = "MYAPP_LOG",            // "" never reads the environment; "debug" enables Debug
	// lowest_level = .Debug, has_lowest_level = true, // an explicit level wins over env_var
}, context.allocator)
if ok {
	context.logger = logger
	applog.write_start(state)
}
defer if ok { applog.destroy(state) }
```

`Options{}` is valid: `app.log`, label `app`, level INFO, and no
environment read in any environment. Level precedence in
`install_with_options`: an explicit `lowest_level`
(`has_lowest_level`) wins; otherwise a set `env_var` read as exactly
`debug` gives DEBUG; otherwise INFO. A host app reproduces its legacy
names purely through these options - for example file `fdm.log`,
labels `service`/`ui`/`host` and `env_var = "FDM_LOG"` give the old
file, labels and `FDM_LOG=debug` gate back unchanged.

`file_name` must be one safe filename component (`valid_file_name`): at most 253 bytes, valid UTF-8,
not `""`, `"."` or `".."`, no NUL/control runes, `/`, `\`, `:`, other
Windows-reserved characters, Windows device stems (`CON`, `NUL.log`,
`COM1`, including superscript-digit forms), or a trailing `.`/space;
traversal such
as `../evil.log` is rejected before anything is allocated. A custom
`process_label` (`valid_process_label`, at most 128 bytes, no
controls, `[`/`]` or separators) is cloned once at install and freed
by `destroy`, and `file_name` is folded into the owned paths, so both
caller strings are needed only during the install call. A non-empty
`env_var` must be printable ASCII without `=` or whitespace
(`valid_env_var_name`); `""` means no environment read. No per-line
allocation is added, and the default path clones nothing for the
label (an empty label, or the literal `app`, selects the default).
Never log cookies, auth values, header values, POST data, or URL query
strings/fragments: `redact_url` keeps scheme + host + path only.

## Structured fields, formats and outputs (D2)

`Options{}` still reproduces the legacy behaviour exactly: text
lines, one rotated file (`.1`), stderr only when `mirror_stderr`
was passed. Three additive options extend it:

- `format = .Json_Lines` renders one JSON object per line
  (`ts`, `level`, `process`, `pid`, `component`, `message`, then
  fields). The default `.Text` is unchanged.
- `outputs` replaces the destinations; each output carries its
  own format (`output_file(.Text)`, `output_stderr(.Json_Lines)`).
  Empty means the legacy default (file, plus stderr when
  `mirror_stderr`). Outputs are cloned at install.
- `max_backups` keeps that many rotated files (`.1` .. `.<n>`,
  oldest deleted; 0 = 1, valid range 1..99) and `max_bytes`
  overrides the 2 MiB per-file cap. Out-of-range values fail
  install before allocating.

Fields attach to a direct call (the `core:log` logger proc has no
field channel). They honour the installed lowest level and add
no allocation per line:

```odin
applog.info_fields(state, "download done", {
	applog.field_str("file", "a b.bin"),
	applog.field_i64("size", 42),
	applog.field_u64("id", 7),
	applog.field_f64("ratio", 1.5),
	applog.field_bool("ok", true),
})
applog.warn_fields(state, "retrying", {applog.field_str("error", err_text)})
// debug_fields / error_fields likewise; write_fields(state, level, text, fields) is the general form.
```

Text output appends `key=value` pairs (a string with spaces,
quotes or controls is double-quoted with escapes; an empty key,
or a key with spaces/`=`/quotes/controls, is skipped). JSON
output embeds `"key":value` with full string escaping;
non-finite `f64` values become `null`. In JSON, a `write_start`/`write_exit`
line is a normal object whose `message` holds the
`=== start ...` text.
