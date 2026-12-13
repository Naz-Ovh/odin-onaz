package applog

// One central log file for every process: <data dir>/logs/<file_name>.
// The caller picks the file name (default app.log), the process label
// written as "<label>[pid]" (default app) and optionally the name of
// an environment variable whose "debug" value lowers the level; this
// package hardcodes no app's names. Appended with O_APPEND, one whole
// line per write, so concurrent processes never interleave inside a
// line. A Logger_Proc for core:log (set as context.logger once in
// each process main), rotation to "<file_name>.1" past MAX_BYTES,
// start/exit lines, and URL redaction for
// anything a caller might accidentally hand over (query strings,
// fragments, and userinfo are stripped; scheme + host + path stay).
// OS-agnostic: core:os/core:log/core:time/core:sync only. The caller
// decides whether stderr is a terminal (core:terminal in the mains)
// and passes mirror_stderr; applog itself never guesses. No
// background thread, no timer, no allocation per line: each call
// formats into a fixed stack buffer and opens/appends/closes the file.

import "base:runtime"
import "core:log"
import "core:os"
import "core:sync"
import "core:time"
import "core:unicode/utf8"

MAX_BYTES :: 2 * 1024 * 1024
LINE_MAX :: 4096
LOGS_DIR_NAME :: "logs"
DEFAULT_FILE_NAME :: "app.log"
DEFAULT_LABEL :: "app"
// 253 so the rotated "<file_name>.1" also fits a 255-byte component.
FILE_NAME_MAX :: 253
LABEL_MAX :: 128

// Options selects the app-specific parts of install_with_options.
// The zero value is valid and means: file_name=DEFAULT_FILE_NAME,
// process_label=DEFAULT_LABEL, lowest level Info, and no
// environment read (env_var=""). A caller that wants an env switch
// sets env_var to its own variable's name; an explicit
// lowest_level (has_lowest_level) then wins over it (see
// install_with_options). file_name and process_label are used only
// during the install call: file_name is folded into the owned paths
// and a non-empty process_label is cloned, so callers may free
// their strings after.
Options :: struct {
	file_name:        string,
	process_label:   string,
	env_var:         string,
	lowest_level:    log.Level,
	has_lowest_level: bool,
}

// valid_file_name reports whether name is one safe filename
// component on every OS: not empty, not "." or "..", at most
// FILE_NAME_MAX bytes, valid UTF-8, and no NUL/control runes
// (U+0000..U+001F and U+007F..U+009F), separators ('/', '\\', ':'),
// Windows-reserved characters, Windows device names (see
// is_windows_device_name), or a trailing '.' or space (which
// Windows would strip, aliasing another file).
valid_file_name :: proc(name: string) -> bool {
	if len(name) == 0 || len(name) > FILE_NAME_MAX {
		return false
	}
	if name == "." || name == ".." {
		return false
	}
	if name[len(name) - 1] == '.' || name[len(name) - 1] == ' ' {
		return false
	}
	if !utf8.valid_string(name) {
		return false
	}
	at := 0
	for at < len(name) {
		r, size := utf8.decode_rune_in_string(name[at:])
		if size <= 0 {
			return false
		}
		if r < 0x20 || (r >= 0x7f && r <= 0x9f) {
			return false
		}
		switch r {
		case '/', '\\', ':', '*', '?', '"', '<', '>', '|':
			return false
		}
		at += size
	}
	if is_windows_device_name(name) {
		return false
	}
	return true
}

ascii_lower :: proc(c: byte) -> byte {
	if c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}

// is_windows_device_name reports whether the stem of name (the
// part before the first '.', with trailing spaces stripped, as
// Win32 does) is a reserved device name, case-insensitively:
// CON, PRN, AUX, NUL, COM0..COM9, LPT0..LPT9. A COM/LPT digit may
// also be a Win32 superscript digit (U+00B9..U+00B3, i.e. 1, 2, 3);
// "com10", "console" and "com\u2074" are not device names.
is_windows_device_name :: proc(name: string) -> bool {
	stem_end := len(name)
	for i in 0 ..< len(name) {
		if name[i] == '.' {
			stem_end = i
			break
		}
	}
	stem := name[:stem_end]
	for len(stem) > 0 && stem[len(stem) - 1] == ' ' {
		stem = stem[:len(stem) - 1]
	}
	if len(stem) == 3 {
		a := ascii_lower(stem[0])
		b := ascii_lower(stem[1])
		c := ascii_lower(stem[2])
		return (a == 'c' && b == 'o' && c == 'n') || (a == 'p' && b == 'r' && c == 'n') || (a == 'a' && b == 'u' && c == 'x') || (a == 'n' && b == 'u' && c == 'l')
	}
	if len(stem) < 4 {
		return false
	}
	a := ascii_lower(stem[0])
	b := ascii_lower(stem[1])
	c := ascii_lower(stem[2])
	is_com := a == 'c' && b == 'o' && c == 'm'
	is_lpt := a == 'l' && b == 'p' && c == 't'
	if !is_com && !is_lpt {
		return false
	}
	rest := stem[3:]
	if len(rest) == 1 {
		digit := rest[0]
		return digit >= '0' && digit <= '9'
	}
	r, size := utf8.decode_rune_in_string(rest)
	if size != len(rest) {
		return false
	}
	return r == 0x00b9 || r == 0x00b2 || r == 0x00b3
}

// valid_process_label reports whether label may appear verbatim
// in "<label>[pid]": 1..LABEL_MAX bytes, no NUL/control bytes
// (the < 0x20 check includes NUL and newlines, keeping one log
// call on one physical line) and no '[', ']' or separators.
// An empty Options.process_label means "use DEFAULT_LABEL";
// it is not a valid explicit label.
valid_process_label :: proc(label: string) -> bool {
	if len(label) == 0 || len(label) > LABEL_MAX {
		return false
	}
	for i in 0 ..< len(label) {
		c := label[i]
		if c < 0x20 || c == 0x7f || c == '[' || c == ']' || c == '/' || c == '\\' {
			return false
		}
	}
	return true
}

// valid_env_var_name reports whether name (when non-empty) may be
// looked up as the caller's debug-switch variable: printable
// ASCII (0x21..0x7e) with no '=', whitespace, NUL or
// control byte (an empty name is not passed here; install treats
// "" as "no environment read").
valid_env_var_name :: proc(name: string) -> bool {
	if len(name) == 0 {
		return false
	}
	for i in 0 ..< len(name) {
		c := name[i]
		if c < 0x21 || c > 0x7e || c == '=' {
			return false
		}
	}
	return true
}

// state_label is the label written for state: the cloned custom
// label when present, otherwise DEFAULT_LABEL. The default path
// stores no label and clones nothing.
state_label :: proc(state: ^Data) -> string {
	if state != nil && len(state.process_label) > 0 {
		return state.process_label
	}
	return DEFAULT_LABEL
}

// Data owns the cloned paths and the mutex guarding rotation within
// this process. Zero value is not usable; install makes a valid one.
// Owned by the allocator passed to install, freed by destroy.
Data :: struct {
	mu:             sync.Mutex,
	allocator:      runtime.Allocator,
	logs_dir:       string,
	path:           string,
	rotated_path:   string,
	process_label:  string, // owned clone when non-empty; "" = DEFAULT_LABEL
	pid:            int,
	mirror_stderr:  bool,
	max_bytes:      i64,
}

// install is the short form for any app: the generic default file
// name (DEFAULT_FILE_NAME), the caller's process_label ("" selects
// DEFAULT_LABEL), level Info, and no environment read. Use
// install_with_options when the app needs its own file name, an
// env-var-named debug switch, or an explicit level. The file and
// its folder are created on first write, not here. Caller keeps
// state and calls destroy once. Assigning the result to
// context.logger must happen at a proc body top level: Odin
// restores context mutations at nested-block exit, so an
// assignment inside an if never reaches later calls (the mains
// therefore run their body through a small *_logged proc).
@(require_results)
install :: proc(data_dir: string, process_label: string, mirror_stderr: bool, allocator := context.allocator) -> (logger: log.Logger, state: ^Data, ok: bool) {
	return install_with_options(data_dir, mirror_stderr, Options{process_label = process_label}, allocator)
}

// install_with_options installs the caller-chosen app identity: the
// log file_name (one safe component, see valid_file_name; "" selects
// DEFAULT_FILE_NAME), the process_label written as "<label>[pid]"
// ("" selects DEFAULT_LABEL), and the lowest log level. Level
// precedence: an explicit lowest_level (has_lowest_level) wins;
// otherwise, when env_var names an environment variable and its
// value is exactly "debug", Debug; otherwise Info. env_var is only
// a name supplied by the caller - this package hardcodes no app's
// variable, file name or label. Invalid names, labels or env-var
// names fail before any allocation and return ok=false.
@(require_results)
install_with_options :: proc(data_dir: string, mirror_stderr: bool, options: Options, allocator := context.allocator) -> (logger: log.Logger, state: ^Data, ok: bool) {
	file_name := options.file_name
	if len(file_name) == 0 {
		file_name = DEFAULT_FILE_NAME
	}
	if !valid_file_name(file_name) {
		return {}, nil, false
	}
	if len(options.process_label) > 0 && !valid_process_label(options.process_label) {
		return {}, nil, false
	}
	if len(options.env_var) > 0 && !valid_env_var_name(options.env_var) {
		return {}, nil, false
	}
	made, merr := new(Data, allocator)
	if merr != nil {
		return {}, nil, false
	}
	state = made
	state.allocator = allocator
	state.pid = os.get_pid()
	state.mirror_stderr = mirror_stderr
	state.max_bytes = MAX_BYTES
	logs_dir, derr := join_owned(data_dir, LOGS_DIR_NAME, allocator)
	if derr != nil {
		destroy(state)
		return {}, nil, false
	}
	state.logs_dir = logs_dir
	path, perr := join_owned(logs_dir, file_name, allocator)
	if perr != nil {
		destroy(state)
		return {}, nil, false
	}
	state.path = path
	rotated, rerr := join_owned_suffix(logs_dir, file_name, ".1", allocator)
	if rerr != nil {
		destroy(state)
		return {}, nil, false
	}
	state.rotated_path = rotated
	// A custom label is cloned once here and freed by destroy. A
	// label equal to DEFAULT_LABEL needs no clone: the empty
	// process_label already selects it, so the default path allocates
	// nothing extra for the label.
	if len(options.process_label) > 0 && options.process_label != DEFAULT_LABEL {
		label, lerr := clone_owned(options.process_label, allocator)
		if lerr != nil {
			destroy(state)
			return {}, nil, false
		}
		state.process_label = label
	}
	lowest := log.Level.Info
	if options.has_lowest_level {
		lowest = options.lowest_level
	} else if len(options.env_var) > 0 {
		if value, found := os.lookup_env(options.env_var, allocator); found {
			debug := value == "debug"
			delete(value, allocator)
			if debug {
				lowest = log.Level.Debug
			}
		}
	}
	logger = log.Logger{procedure = logger_proc, data = rawptr(state), lowest_level = lowest, options = {}}
	return logger, state, true
}

// destroy frees every string install cloned plus the Data itself,
// with the allocator install was given. The Logger must not be used
// afterwards (clear context.logger first in the owning main).
destroy :: proc(state: ^Data) {
	if state == nil {
		return
	}
	allocator := state.allocator
	if len(state.logs_dir) > 0 {
		delete(state.logs_dir, allocator)
	}
	if len(state.path) > 0 {
		delete(state.path, allocator)
	}
	if len(state.rotated_path) > 0 {
		delete(state.rotated_path, allocator)
	}
	if len(state.process_label) > 0 {
		delete(state.process_label, allocator)
	}
	free(state, allocator)
}

// log_path borrows the owned log file path (valid until destroy).
log_path :: proc(state: ^Data) -> string {
	if state == nil {
		return ""
	}
	return state.path
}

join_owned :: proc(dir: string, name: string, allocator: runtime.Allocator) -> (out: string, err: runtime.Allocator_Error) {
	return join_owned_suffix(dir, name, "", allocator)
}

// clone_owned copies text under allocator (the custom process label).
@(require_results)
clone_owned :: proc(text: string, allocator: runtime.Allocator) -> (out: string, err: runtime.Allocator_Error) {
	buf := make([]byte, len(text), allocator) or_return
	for i in 0 ..< len(text) {
		buf[i] = text[i]
	}
	return string(buf), nil
}

// checked_join_total sums the exact joined length: dir, the
// separator only when one will be emitted, name and suffix.
// Every addition is guarded against int overflow; negative
// inputs (impossible from real string lengths) also fail.
@(require_results)
checked_join_total :: proc(dir_len: int, sep_len: int, name_len: int, suffix_len: int) -> (total: int, ok: bool) {
	if dir_len < 0 || sep_len < 0 || name_len < 0 || suffix_len < 0 {
		return 0, false
	}
	total = dir_len
	if sep_len > max(int) - total {
		return 0, false
	}
	total += sep_len
	if name_len > max(int) - total {
		return 0, false
	}
	total += name_len
	if suffix_len > max(int) - total {
		return 0, false
	}
	total += suffix_len
	return total, true
}

@(require_results)
join_owned_suffix :: proc(dir: string, name: string, suffix: string, allocator: runtime.Allocator) -> (out: string, err: runtime.Allocator_Error) {
	trimmed := dir
	for len(trimmed) > 1 && trimmed[len(trimmed) - 1] == '/' {
		trimmed = trimmed[:len(trimmed) - 1]
	}
	sep_len := 0
	if len(trimmed) > 0 {
		sep_len = 1
	}
	total, tok := checked_join_total(len(trimmed), sep_len, len(name), len(suffix))
	if !tok {
		return "", .Invalid_Argument
	}
	buf := make([]byte, total, allocator) or_return
	at := 0
	for i in 0 ..< len(trimmed) {
		buf[at] = trimmed[i]
		at += 1
	}
	if len(trimmed) > 0 {
		buf[at] = '/'
		at += 1
	}
	for i in 0 ..< len(name) {
		buf[at] = name[i]
		at += 1
	}
	for i in 0 ..< len(suffix) {
		buf[at] = suffix[i]
		at += 1
	}
	return string(buf[:at]), nil
}

logger_proc :: proc(data: rawptr, level: log.Level, text: string, options: log.Options, location: runtime.Source_Code_Location) {
	_ = options
	state := cast(^Data)data
	if state == nil {
		return
	}
	buf: [LINE_MAX]byte
	line := Line_Buf{data = buf[:]}
	begin_line(&line, state, level_name(level), component_of(location.file_path))
	put_text(&line, ": ")
	put_text_clean(&line, text)
	finish_line(&line)
	write_line(state, line.data[:line.len])
}

level_name :: proc(level: log.Level) -> string {
	switch level {
	case .Debug:
		return "DEBUG"
	case .Info:
		return "INFO"
	case .Warning:
		return "WARN"
	case .Error:
		return "ERROR"
	case .Fatal:
		return "ERROR"
	}
	return "INFO"
}

// component_of derives the component from the caller file: the stem
// with any _linux/_windows/_darwin/_freebsd suffix dropped, so
// service_loop_linux.odin logs as "service_loop". Borrows file.
component_of :: proc(file: string) -> string {
	start := 0
	for i in 0 ..< len(file) {
		if file[i] == '/' {
			start = i + 1
		}
	}
	end := len(file)
	for i := len(file) - 1; i >= start; i -= 1 {
		if file[i] == '.' {
			end = i
			break
		}
	}
	if end <= start {
		return "app"
	}
	stem := file[start:end]
	for suffix in ([?]string{"_linux", "_windows", "_darwin", "_freebsd"}) {
		if len(stem) > len(suffix) && stem[len(stem) - len(suffix):] == suffix {
			return stem[:len(stem) - len(suffix)]
		}
	}
	return stem
}

Line_Buf :: struct {
	data: []byte,
	len:  int,
}

put_byte :: proc(line: ^Line_Buf, c: byte) {
	if line.len < len(line.data) {
		line.data[line.len] = c
		line.len += 1
	}
}

put_text :: proc(line: ^Line_Buf, text: string) {
	for i in 0 ..< len(text) {
		put_byte(line, text[i])
	}
}

// put_text_clean flattens embedded newlines so one log call stays
// exactly one physical line (the atomic-append invariant).
put_text_clean :: proc(line: ^Line_Buf, text: string) {
	for i in 0 ..< len(text) {
		c := text[i]
		if c == '\n' || c == '\r' {
			c = ' '
		}
		put_byte(line, c)
	}
}

put_u64_pad :: proc(line: ^Line_Buf, value: u64, width: int) {
	digits: [20]byte
	at := len(digits)
	v := value
	if v == 0 {
		at -= 1
		digits[at] = '0'
	}
	for v > 0 {
		at -= 1
		digits[at] = byte(48 + v % 10)
		v /= 10
	}
	for _ in (len(digits) - at) ..< width {
		put_byte(line, '0')
	}
	for i in at ..< len(digits) {
		put_byte(line, digits[i])
	}
}

put_i64 :: proc(line: ^Line_Buf, value: i64) {
	if value < 0 {
		put_byte(line, '-')
		put_u64_pad(line, u64(-(value + 1)) + 1, 1)
		return
	}
	put_u64_pad(line, u64(value), 1)
}

put_timestamp :: proc(line: ^Line_Buf, moment: time.Time) {
	dt, valid := time.time_to_datetime(moment)
	year: u64 = 0
	month: u64 = 0
	day: u64 = 0
	hour: u64 = 0
	minute: u64 = 0
	second: u64 = 0
	millis: u64 = 0
	if valid {
		if dt.year >= 0 {
			year = u64(dt.year)
		}
		month = u64(dt.month)
		day = u64(dt.day)
		hour = u64(dt.hour)
		minute = u64(dt.minute)
		second = u64(dt.second)
		if dt.nano > 0 {
			millis = u64(dt.nano) / 1_000_000
		}
	}
	put_u64_pad(line, year, 4)
	put_byte(line, '-')
	put_u64_pad(line, month, 2)
	put_byte(line, '-')
	put_u64_pad(line, day, 2)
	put_byte(line, 'T')
	put_u64_pad(line, hour, 2)
	put_byte(line, ':')
	put_u64_pad(line, minute, 2)
	put_byte(line, ':')
	put_u64_pad(line, second, 2)
	put_byte(line, '.')
	put_u64_pad(line, millis, 3)
	put_byte(line, 'Z')
}

// begin_line writes "<ts> <LEVEL padded> <process>[pid] <component>".
begin_line :: proc(line: ^Line_Buf, state: ^Data, level_text: string, component: string) {
	put_timestamp(line, time.now())
	put_byte(line, ' ')
	put_text(line, level_text)
	for _ in len(level_text) ..< 5 {
		put_byte(line, ' ')
	}
	put_byte(line, ' ')
	put_text(line, state_label(state))
	put_byte(line, '[')
	put_i64(line, i64(state.pid))
	put_byte(line, ']')
	put_byte(line, ' ')
	put_text_clean(line, component)
}

finish_line :: proc(line: ^Line_Buf) {
	put_byte(line, '\n')
}

// write_start appends "=== start <process> pid=<n> args=<redacted>".
// Args pass through redact_url piece by piece, so a URL argument
// loses its query, fragment and userinfo before it reaches disk.
write_start :: proc(state: ^Data) {
	if state == nil {
		return
	}
	buf: [LINE_MAX]byte
	line := Line_Buf{data = buf[:]}
	begin_line(&line, state, "INFO", "app")
	put_text(&line, ": === start ")
	put_text(&line, state_label(state))
	put_text(&line, " pid=")
	put_i64(&line, i64(state.pid))
	put_text(&line, " args=")
	redact_buf: [512]byte
	for arg, idx in os.args {
		if idx > 0 {
			put_byte(&line, ' ')
		}
		put_text_clean(&line, redact_url(arg, redact_buf[:]))
	}
	finish_line(&line)
	write_line(state, line.data[:line.len])
}

// write_exit appends "=== exit <process> pid=<n> code=<n>".
write_exit :: proc(state: ^Data, code: int) {
	if state == nil {
		return
	}
	buf: [LINE_MAX]byte
	line := Line_Buf{data = buf[:]}
	begin_line(&line, state, "INFO", "app")
	put_text(&line, ": === exit ")
	put_text(&line, state_label(state))
	put_text(&line, " pid=")
	put_i64(&line, i64(state.pid))
	put_text(&line, " code=")
	put_i64(&line, i64(code))
	finish_line(&line)
	write_line(state, line.data[:line.len])
}

// write_line opens the log append-only, rotates when the next line
// would pass the cap, writes the whole line, and closes. Per-line
// open is deliberate: another process may have renamed the file, and
// opening by path always lands on the current log file. The mutex
// serializes threads of this process; O_APPEND plus one write per
// line serializes processes with each other. Failures never panic:
// a broken file still mirrors to stderr when enabled.
write_line :: proc(state: ^Data, line: []byte) {
	if state == nil || len(line) == 0 {
		return
	}
	sync.mutex_lock(&state.mu)
	defer sync.mutex_unlock(&state.mu)
	if merr := os.make_directory_all(state.logs_dir, os.Permissions{.Read_User, .Write_User, .Execute_User}); merr != nil && merr != .Exist {
		mirror_line(state, line)
		return
	}
	handle, oerr := os.open(state.path, {.Write, .Append, .Create}, os.Permissions_Default_File)
	if oerr != nil {
		mirror_line(state, line)
		return
	}
	size, serr := os.seek(handle, 0, .End)
	if serr == nil && size > 0 && size + i64(len(line)) > state.max_bytes {
		_ = os.close(handle)
		rotate(state)
		handle, oerr = os.open(state.path, {.Write, .Append, .Create}, os.Permissions_Default_File)
		if oerr != nil {
			mirror_line(state, line)
			return
		}
	}
	sent := 0
	for sent < len(line) {
		n, werr := os.write(handle, line[sent:])
		if werr != nil || n == 0 {
			break
		}
		sent += n
	}
	_ = os.close(handle)
	mirror_line(state, line)
}

mirror_line :: proc(state: ^Data, line: []byte) {
	if !state.mirror_stderr || os.stderr == nil {
		return
	}
	sent := 0
	for sent < len(line) {
		n, werr := os.write(os.stderr, line[sent:])
		if werr != nil || n == 0 {
			return
		}
		sent += n
	}
}

// rotate renames the log file to "<file>.1". A racing
// process may win the rename, or the destination may exist on
// platforms whose rename refuses to replace: both are tolerated by
// retrying once after removing the destination, and by ignoring a
// final failure. Lines already written are never in the renamed-away
// file's successor path: the next open by path creates a fresh
// log file, so the current line still lands.
rotate :: proc(state: ^Data) {
	if rerr := os.rename(state.path, state.rotated_path); rerr == nil {
		return
	}
	_ = os.remove(state.rotated_path)
	_ = os.rename(state.path, state.rotated_path)
}

// redact_url writes scheme://host/path (no userinfo, query, or
// fragment) into buf and returns it as a string borrowing buf.
// Without a scheme it strips query/fragment and any userinfo in the
// first segment. Output is truncated at len(buf).
redact_url :: proc(url: string, buf: []byte) -> string {
	at := 0
	emit := proc(buf: []byte, at: ^int, text: string) {
		for i in 0 ..< len(text) {
			if at^ < len(buf) {
				buf[at^] = text[i]
				at^ += 1
			}
		}
	}
	end := len(url)
	for i in 0 ..< len(url) {
		if url[i] == '?' || url[i] == '#' {
			end = i
			break
		}
	}
	body := url[:end]
	has_scheme := false
	scheme_end := -1
	for i in 0 ..< len(body) - 2 {
		if body[i] == ':' && body[i + 1] == '/' && body[i + 2] == '/' {
			scheme_end = i
			has_scheme = true
			break
		}
	}
	rest := body
	if has_scheme {
		emit(buf, &at, body[:scheme_end + 3])
		rest = body[scheme_end + 3:]
	}
	authority_end := len(rest)
	for i in 0 ..< len(rest) {
		if rest[i] == '/' {
			authority_end = i
			break
		}
	}
	authority := rest[:authority_end]
	host := authority
	for i in 0 ..< len(authority) {
		if authority[i] == '@' {
			host = authority[i + 1:]
		}
	}
	emit(buf, &at, host)
	emit(buf, &at, rest[authority_end:])
	return string(buf[:at])
}
