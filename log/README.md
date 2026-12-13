# onaz:log

Import as `import applog "onaz:log"`: the package name stays `applog`
because Odin forbids a second `package log` next to `core:log`.

One central log file for every process: `<data dir>/logs/<file_name>`,
appended one whole line per write (O_APPEND open/append/close per line),
rotating to `<file_name>.1` past 2 MiB, plus start/exit lines and URL
redaction. Any Odin app may use it: `install` is the unchanged Fast
Download Manager default (`fdm.log`, the `Process` label, `FDM_LOG`),
and `install_with_options` lets a caller pick the file name, the
process label and an explicit lowest log level. OS-agnostic
(core:os/core:log/core:time/core:sync/core:unicode/utf8 only); the caller decides stderr
mirroring because the terminal check lives outside the allowed imports here.

```odin
import applog "onaz:log"
import "core:log"

logger, state, ok := applog.install(data_dir, .Service, mirror_stderr, context.allocator)
if ok {
    context.logger = logger
    applog.write_start(state)
    defer applog.destroy(state)
}
// then anywhere, including worker threads handed this context:
log.infof("download started id=%d file=%s", id, name)
```

For any other app, pick the name, label and level explicitly:

```odin
import applog "onaz:log"
import "core:log"

logger, state, ok := applog.install_with_options(data_dir, .Service, mirror_stderr, applog.Options{
	file_name = "myapp.log",          // "" would keep fdm.log
	process_label = "worker",         // "" would keep the Process label
	lowest_level = .Debug, has_lowest_level = true, // FDM_LOG is never read here
}, context.allocator)
if ok {
	context.logger = logger
	applog.write_start(state)
	defer applog.destroy(state)
}
```

`Options{}` is valid and means the defaults above with level Info
(the environment is not consulted). `file_name` must be one safe
filename component (`valid_file_name`): at most 253 bytes, valid UTF-8,
not `""`, `"."` or `".."`, no NUL/control runes, `/`, `\`, `:`, other
Windows-reserved characters, Windows device stems (`CON`, `NUL.log`,
`COM1`, including superscript-digit forms), or a trailing `.`/space;
traversal such
as `../evil.log` is rejected before anything is allocated. A custom
`process_label` (`valid_process_label`, at most 128 bytes, no
controls, `[`/`]` or separators) is cloned once at install and freed
by `destroy`, and `file_name` is folded into the owned paths, so both
caller strings are needed only during the install call. No per-line
allocation is added, and the legacy `install` path clones nothing for
the label or file name (an empty label selects the `Process` name).
Never log cookies, auth values, header values, POST data, or URL query
strings/fragments: `redact_url` keeps scheme + host + path only.
