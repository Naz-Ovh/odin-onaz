package applog

// One central log file for every process: <data dir>/logs/<file_name>.
// The caller picks the file name (default app.log), the process label
// written as "<label>[pid]" (default app) and optionally the name of
// an environment variable whose "debug" value lowers the level; this
// package hardcodes no app's names. Appended with O_APPEND, one whole
// line per write, so concurrent processes never interleave inside a
// line. A Logger_Proc for core:log (set as context.logger once in
// each process main), rotation to "<file_name>.1" .. ".<backups>"
// past MAX_BYTES, start/exit lines, structured key=value fields
// and JSON-lines output (fields.odin), several outputs at once
// (rotated file and/or stderr, each text or JSON), and URL
// redaction for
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

MAX_BYTES :: 2 * 1024 * 1024
LINE_MAX :: 4096
LOGS_DIR_NAME :: "logs"
DEFAULT_FILE_NAME :: "app.log"
DEFAULT_LABEL :: "app"
// 253 so the rotated "<file_name>.1" also fits a 255-byte component.
FILE_NAME_MAX :: 253
LABEL_MAX :: 128
// Default rotated backups kept ("<file_name>.1"); Options.max_backups
// raises it (Options{} keeps this default for existing callers).
DEFAULT_BACKUPS :: 1
MAX_BACKUPS :: 99

// Line_Format selects how one log line is rendered.
Line_Format :: enum {
	Text, // "<ts> <LEVEL> <process>[pid] <component>: <message> [k=v ...]"
	Json_Lines, // one JSON object per line (see fields.odin)
}

// Output_Kind selects where a rendered line goes.
Output_Kind :: enum {
	File,
	Stderr,
}

// Output is one destination. has_format=false uses the install
// Options.format; the output_file/output_stderr constructors set
// it explicitly.
Output :: struct {
	kind:       Output_Kind,
	format:     Line_Format,
	has_format: bool,
}

output_file :: proc(format: Line_Format) -> Output {
	return Output{kind = .File, format = format, has_format = true}
}

output_stderr :: proc(format: Line_Format) -> Output {
	return Output{kind = .Stderr, format = format, has_format = true}
}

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
	// format is the default line format for every output without
	// its own (.Text, the zero value, keeps the legacy lines).
	format:           Line_Format,
	// outputs replaces the default destinations (file, plus
	// stderr when mirror_stderr was passed) when non-empty. It is
	// cloned at install; the caller may free it after.
	outputs:          []Output,
	// max_backups is the number of rotated files kept; 0 selects
	// DEFAULT_BACKUPS (1). Negative or > MAX_BACKUPS fails install.
	max_backups:      int,
	// max_bytes overrides MAX_BYTES per file; 0 selects the
	// default. Negative fails install. Tests may also assign
	// state.max_bytes directly, as before.
	max_bytes:        i64,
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
	mirror_stderr:  bool, // derived: any Stderr output configured
	max_bytes:      i64,
	lowest_level:   log.Level,
	format:         Line_Format,
	outputs:        []Output, // owned clone, freed by destroy
	max_backups:    int,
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
	if options.max_backups < 0 || options.max_backups > MAX_BACKUPS || options.max_bytes < 0 {
		return {}, nil, false
	}
	for out in options.outputs {
		switch out.kind {
		case .File, .Stderr:
		case:
			return {}, nil, false
		}
		switch out.format {
		case .Text, .Json_Lines:
		case:
			return {}, nil, false
		}
	}
	made, merr := new(Data, allocator)
	if merr != nil {
		return {}, nil, false
	}
	state = made
	state.allocator = allocator
	state.pid = os.get_pid()
	state.mirror_stderr = mirror_stderr
	state.format = options.format
	state.max_backups = options.max_backups
	if state.max_backups == 0 {
		state.max_backups = DEFAULT_BACKUPS
	}
	state.max_bytes = options.max_bytes
	if state.max_bytes == 0 {
		state.max_bytes = MAX_BYTES
	}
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
	state.lowest_level = lowest
	if !install_outputs(state, mirror_stderr, options, allocator) {
		destroy(state)
		return {}, nil, false
	}
	logger = log.Logger{procedure = logger_proc, data = rawptr(state), lowest_level = lowest, options = {}}
	return logger, state, true
}

// install_outputs resolves the destination list into owned state:
// the caller's outputs when given (format filled from
// options.format where unset), otherwise the legacy default of
// the file plus stderr when mirror_stderr is set. mirror_stderr
// is re-derived from the resolved list.
install_outputs :: proc(state: ^Data, mirror_stderr: bool, options: Options, allocator: runtime.Allocator) -> bool {
	if len(options.outputs) > 0 {
		owned, aerr := make([]Output, len(options.outputs), allocator)
		if aerr != nil {
			return false
		}
		for out, i in options.outputs {
			owned[i] = out
			if !owned[i].has_format {
				owned[i].format = state.format
				owned[i].has_format = true
			}
			if owned[i].kind == .Stderr {
				state.mirror_stderr = true
			}
		}
		state.outputs = owned
		return true
	}
	count := mirror_stderr ? 2 : 1
	owned, aerr := make([]Output, count, allocator)
	if aerr != nil {
		return false
	}
	owned[0] = Output{kind = .File, format = state.format, has_format = true}
	if mirror_stderr {
		owned[1] = Output{kind = .Stderr, format = state.format, has_format = true}
	}
	state.outputs = owned
	return true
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
	if len(state.outputs) > 0 {
		delete(state.outputs, allocator)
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
	emit(cast(^Data)data, level, text, nil, component_of(location.file_path))
}

// emit renders one line in each format the outputs use (stack
// buffers only, no allocation) and writes it, under the state
// mutex, to every configured output. force bypasses the level
// filter (start/exit lines always land, as before).
emit :: proc(state: ^Data, level: log.Level, text: string, fields: []Field, component: string, force := false) {
	if state == nil {
		return
	}
	if !force && level < state.lowest_level {
		return
	}
	need_text := false
	need_json := false
	for out in state.outputs {
		switch out.format {
		case .Text:
			need_text = true
		case .Json_Lines:
			need_json = true
		}
	}
	if !need_text && !need_json {
		need_text = true
	}
	text_buf: [LINE_MAX]byte
	text_line := Line_Buf{data = text_buf[:]}
	if need_text {
		begin_line(&text_line, state, level_name(level), component)
		put_text(&text_line, ": ")
		put_text_clean(&text_line, text)
		put_fields_text(&text_line, fields)
		finish_line(&text_line)
	}
	json_buf: [LINE_MAX]byte
	json_line := Line_Buf{data = json_buf[:]}
	if need_json {
		begin_json_line(&json_line, state, level_name(level), component)
		put_json_message(&json_line, text)
		finish_json_line(&json_line, fields)
	}
	sync.mutex_lock(&state.mu)
	defer sync.mutex_unlock(&state.mu)
	wrote := false
	for out in state.outputs {
		line_data := need_json && out.format == .Json_Lines ? json_line.data[:json_line.len] : text_line.data[:text_line.len]
		switch out.kind {
		case .File:
			wrote = write_file_line(state, line_data) || wrote
		case .Stderr:
			wrote = write_stderr_line(line_data) || wrote
		}
	}
	if !wrote && len(state.outputs) == 0 && state.mirror_stderr {
		write_stderr_line(text_line.data[:text_line.len])
	}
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
// In JSON output this text is the "message" member.
write_start :: proc(state: ^Data) {
	if state == nil {
		return
	}
	buf: [LINE_MAX]byte
	line := Line_Buf{data = buf[:]}
	put_text(&line, "=== start ")
	put_text_clean(&line, state_label(state))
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
	emit(state, .Info, string(line.data[:line.len]), nil, "app", true)
}

// write_exit appends "=== exit <process> pid=<n> code=<n>".
write_exit :: proc(state: ^Data, code: int) {
	if state == nil {
		return
	}
	buf: [LINE_MAX]byte
	line := Line_Buf{data = buf[:]}
	put_text(&line, "=== exit ")
	put_text_clean(&line, state_label(state))
	put_text(&line, " pid=")
	put_i64(&line, i64(state.pid))
	put_text(&line, " code=")
	put_i64(&line, i64(code))
	emit(state, .Info, string(line.data[:line.len]), nil, "app", true)
}

// write_file_line opens the log append-only (caller holds the
// mutex), rotates when the next line would pass the cap, writes
// the whole line, and closes. Per-line open is deliberate:
// another process may have renamed the file, and opening by path
// always lands on the current log file. O_APPEND plus one write
// per line serializes processes. Reports whether the line landed;
// failures never panic.
write_file_line :: proc(state: ^Data, line: []byte) -> bool {
	if merr := os.make_directory_all(state.logs_dir, os.Permissions{.Read_User, .Write_User, .Execute_User}); merr != nil && merr != .Exist {
		return false
	}
	handle, oerr := os.open(state.path, {.Write, .Append, .Create}, os.Permissions_Default_File)
	if oerr != nil {
		return false
	}
	size, serr := os.seek(handle, 0, .End)
	if serr == nil && size > 0 && size + i64(len(line)) > state.max_bytes {
		_ = os.close(handle)
		rotate(state)
		handle, oerr = os.open(state.path, {.Write, .Append, .Create}, os.Permissions_Default_File)
		if oerr != nil {
			return false
		}
	}
	sent := 0
	ok := true
	for sent < len(line) {
		n, werr := os.write(handle, line[sent:])
		if werr != nil || n == 0 {
			ok = false
			break
		}
		sent += n
	}
	_ = os.close(handle)
	return ok
}

// write_stderr_line writes one whole line to stderr (best effort).
write_stderr_line :: proc(line: []byte) -> bool {
	if os.stderr == nil {
		return false
	}
	sent := 0
	for sent < len(line) {
		n, werr := os.write(os.stderr, line[sent:])
		if werr != nil || n == 0 {
			return false
		}
		sent += n
	}
	return true
}

// rotate keeps state.max_backups rotated files: the oldest kept
// backup is removed, each ".<i>" shifts to ".<i+1>", and the
// current log becomes ".1". A racing process may win a rename,
// or the destination may exist on platforms whose rename refuses
// to replace: both are tolerated by retrying once after removing
// the destination, and by ignoring a final failure. The next
// open by path creates a fresh log file, so the current line
// still lands.
rotate :: proc(state: ^Data) {
	backups := state.max_backups
	if backups < 1 {
		backups = DEFAULT_BACKUPS
	}
	src_buf: [1024]byte
	dst_buf: [1024]byte
	if oldest := backup_path(state, backups, src_buf[:]); len(oldest) > 0 {
		_ = os.remove(oldest)
	}
	for i := backups - 1; i >= 1; i -= 1 {
		src := backup_path(state, i, src_buf[:])
		dst := backup_path(state, i + 1, dst_buf[:])
		if len(src) > 0 && len(dst) > 0 {
			rename_replace(src, dst)
		}
	}
	rename_replace(state.path, state.rotated_path)
}

rename_replace :: proc(src: string, dst: string) {
	if rerr := os.rename(src, dst); rerr == nil {
		return
	}
	_ = os.remove(dst)
	_ = os.rename(src, dst)
}

// backup_path builds "<logs_dir>/<file_name>.<n>" into buf (""
// when it does not fit). The file name is recovered from
// state.path, which install built under logs_dir.
backup_path :: proc(state: ^Data, n: int, buf: []byte) -> string {
	name := state.path
	prefix_len := len(state.logs_dir) + 1 // logs_dir + '/'
	if len(state.path) > prefix_len && state.path[:len(state.logs_dir)] == state.logs_dir {
		name = state.path[prefix_len:]
	}
	line := Line_Buf{data = buf}
	put_text(&line, state.logs_dir)
	put_byte(&line, '/')
	put_text_clean(&line, name)
	put_byte(&line, '.')
	put_i64(&line, i64(n))
	if line.len >= len(buf) {
		return ""
	}
	return string(line.data[:line.len])
}
