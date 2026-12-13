package applog

import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:testing"

test_dir :: proc(t: ^testing.T, name: string) -> (dir: string, ok: bool) {
	raw := fmt.tprintf("/tmp/onaz-applog-%d-%s", os.get_pid(), name)
	_ = os.remove_all(raw)
	if merr := os.make_directory_all(raw); merr != nil {
		testing.expect(t, false, "make test dir")
		return "", false
	}
	cloned, cerr := strings.clone(raw, context.allocator)
	if cerr != nil {
		testing.expect(t, false, "clone test dir")
		return "", false
	}
	return cloned, true
}

test_cleanup :: proc(dir: string) {
	_ = os.remove_all(dir)
	delete(dir, context.allocator)
}

read_log :: proc(t: ^testing.T, dir: string, name: string) -> string {
	path := fmt.tprintf("%s/logs/%s", dir, name)
	data, rerr := os.read_entire_file(path, context.temp_allocator)
	if !testing.expect(t, rerr == nil, "read log file") {
		return ""
	}
	return string(data)
}

// The caller assigns context.logger = logger itself: context is
// passed by value, so an assignment here would not reach the test.
// install_test_logger passes the legacy host-app values (file
// fdm.log, label service, env var FDM_LOG) as caller options, so
// the legacy tests keep their exact file, label and env gate.
install_test_logger :: proc(t: ^testing.T, dir: string) -> (logger: log.Logger, state: ^Data, ok: bool) {
	st: ^Data
	iok: bool
	logger, st, iok = install_with_options(dir, false, Options{file_name = "fdm.log", process_label = "service", env_var = "FDM_LOG"}, context.allocator)
	if !testing.expect(t, iok, "install logger") {
		return {}, nil, false
	}
	return logger, st, true
}

@(test)
test_install_writes_lines :: proc(t: ^testing.T) {
	dir, dok := test_dir(t, "lines")
	if !dok {
		return
	}
	defer test_cleanup(dir)
	logger, state, iok := install_test_logger(t, dir)
	context.logger = logger
	if !iok {
		return
	}
	defer destroy(state)
	write_start(state)
	log.infof("hello file=%s size=%d", "a.bin", 42)
	log.warnf("careful\nsecond line")
	write_exit(state, 0)
	// The second log message carries a newline on purpose: the whole
	// file must still hold exactly four physical lines.
	text := read_log(t, dir, "fdm.log")
	testing.expect(t, strings.contains(text, "=== start service pid="), "start line")
	testing.expect(t, strings.contains(text, "args="), "start args")
	testing.expect(t, strings.contains(text, "hello file=a.bin size=42"), "info line")
	testing.expect(t, strings.count(text, "\n") == 4, "one physical line per write")
	testing.expect(t, strings.contains(text, "=== exit service pid="), "exit line")
	testing.expect(t, strings.contains(text, "code=0"), "exit code")
	testing.expect(t, strings.contains(text, "WARN "), "warn level")
	testing.expect(t, strings.contains(text, "service["), "process tag")
	testing.expect(t, strings.contains(text, "applog_test:"), "component from caller file")
}

@(test)
test_debug_only_with_env :: proc(t: ^testing.T) {
	dir, dok := test_dir(t, "debug")
	if !dok {
		return
	}
	defer test_cleanup(dir)
	_ = os.unset_env("FDM_LOG")
	logger, state, iok := install_test_logger(t, dir)
	context.logger = logger
	if !iok {
		return
	}
	log.debugf("hidden debug")
	log.infof("shown info")
	destroy(state)
	text := read_log(t, dir, "fdm.log")
	testing.expect(t, !strings.contains(text, "hidden debug"), "debug suppressed without env")
	testing.expect(t, strings.contains(text, "shown info"), "info shown")
	_ = os.set_env("FDM_LOG", "debug")
	defer _ = os.unset_env("FDM_LOG")
	logger2, state2, iok2 := install_test_logger(t, dir)
	context.logger = logger2
	if !iok2 {
		return
	}
	defer destroy(state2)
	log.debugf("visible debug")
	text2 := read_log(t, dir, "fdm.log")
	testing.expect(t, strings.contains(text2, "visible debug"), "debug shown with env")
}

@(test)
test_rotation :: proc(t: ^testing.T) {
	dir, dok := test_dir(t, "rotate")
	if !dok {
		return
	}
	defer test_cleanup(dir)
	logger, state, iok := install_test_logger(t, dir)
	context.logger = logger
	if !iok {
		return
	}
	defer destroy(state)
	state.max_bytes = 300
	for n in 0 ..< 8 {
		log.infof("rotation filler line number %d with some padding text", n)
	}
	rotated := read_log(t, dir, "fdm.log.1")
	current := read_log(t, dir, "fdm.log")
	testing.expect(t, len(rotated) > 0, "rotated file exists")
	testing.expect(t, len(current) > 0, "current file exists after rotation")
	testing.expect(t, !strings.contains(current, "number 0"), "old lines moved to rotated file")
}

@(test)
test_survives_external_rename :: proc(t: ^testing.T) {
	dir, dok := test_dir(t, "rename")
	if !dok {
		return
	}
	defer test_cleanup(dir)
	logger, state, iok := install_test_logger(t, dir)
	context.logger = logger
	if !iok {
		return
	}
	defer destroy(state)
	log.infof("before rename")
	// Another process rotating under us: same rename, then our next
	// line must open the fresh path instead of the renamed file.
	_ = os.rename(log_path(state), fmt.tprintf("%s/logs/%s", dir, "fdm.log.1"))
	log.infof("after rename")
	current := read_log(t, dir, "fdm.log")
	testing.expect(t, strings.contains(current, "after rename"), "line after external rename")
	testing.expect(t, !strings.contains(current, "before rename"), "renamed line not in new file")
}

@(test)
test_redact_url :: proc(t: ^testing.T) {
	buf: [256]byte
	cases := [?]struct{url, want: string}{
		{"https://user:secret@example.com:8443/dir/file.bin?token=abc#frag", "https://example.com:8443/dir/file.bin"},
		{"http://example.com/a/b.iso?x=1", "http://example.com/a/b.iso"},
		{"https://example.com/path#only", "https://example.com/path"},
		{"https://example.com/", "https://example.com/"},
		{"relative/path/file.txt?sig=zzz", "relative/path/file.txt"},
		{"user:secret@example.com/path/file.txt?token=zzz", "example.com/path/file.txt"},
		{"--background", "--background"},
		{"", ""},
	}
	for c in cases {
		got := redact_url(c.url, buf[:])
		if got != c.want {
			testing.expect_value(t, got, c.want)
		}
	}
}

@(test)
test_component_of :: proc(t: ^testing.T) {
	testing.expect_value(t, component_of("/x/y/service_loop_linux.odin"), "service_loop")
	testing.expect_value(t, component_of("downloads.odin"), "downloads")
	testing.expect_value(t, component_of(""), "app")
	testing.expect_value(t, component_of("/x/y/main_windows.odin"), "main")
}

install_options_logger :: proc(t: ^testing.T, dir: string, options: Options) -> (logger: log.Logger, state: ^Data, ok: bool) {
	st: ^Data
	iok: bool
	logger, st, iok = install_with_options(dir, false, options, context.allocator)
	if !testing.expect(t, iok, "install_with_options logger") {
		return {}, nil, false
	}
	return logger, st, true
}

@(test)
test_valid_file_name_and_label :: proc(t: ^testing.T) {
	good_names := [?]string{"myapp.log", "app-2026_1.log", ".hidden.log", "a"}
	for name in good_names {
		testing.expect(t, valid_file_name(name), "valid file name")
	}
	bad_names := [?]string{"", ".", "..", "../evil.log", "a/b.log", "a\\b.log", "..\\evil.log", "C:\\evil.log", "a\x00b.log", "a\nb.log", "trailing.", "trailing ", "a:b.log", "a*b", "a?b"}
	for name in bad_names {
		testing.expect(t, !valid_file_name(name), "invalid file name")
	}
	long_name: [FILE_NAME_MAX + 1]byte
	for i in 0 ..< len(long_name) {
		long_name[i] = 'a'
	}
	testing.expect(t, !valid_file_name(string(long_name[:])), "overlong file name")
	testing.expect(t, valid_process_label("worker"), "valid label")
	testing.expect(t, valid_process_label("my app"), "label with space")
	bad_labels := [?]string{"", "a\nb", "a\x00b", "a[b", "a]b", "a/b", "a\\b"}
	for label in bad_labels {
		testing.expect(t, !valid_process_label(label), "invalid label")
	}
	long_label: [LABEL_MAX + 1]byte
	for i in 0 ..< len(long_label) {
		long_label[i] = 'a'
	}
	testing.expect(t, !valid_process_label(string(long_label[:])), "overlong label")
}

@(test)
test_install_with_options_custom :: proc(t: ^testing.T) {
	dir, dok := test_dir(t, "custom")
	if !dok {
		return
	}
	defer test_cleanup(dir)
	_ = os.unset_env("FDM_LOG")
	options := Options{file_name = "myapp.log", process_label = "worker", lowest_level = .Debug, has_lowest_level = true}
	logger, state, iok := install_options_logger(t, dir, options)
	context.logger = logger
	if !iok {
		return
	}
	defer destroy(state)
	testing.expect_value(t, log_path(state), fmt.tprintf("%s/logs/myapp.log", dir))
	testing.expect_value(t, state_label(state), "worker")
	write_start(state)
	log.debugf("custom debug visible")
	log.infof("custom info")
	write_exit(state, 3)
	text := read_log(t, dir, "myapp.log")
	testing.expect(t, strings.contains(text, "worker["), "custom label tag")
	testing.expect(t, strings.contains(text, "=== start worker pid="), "custom start line")
	testing.expect(t, strings.contains(text, "=== exit worker pid="), "custom exit line")
	testing.expect(t, strings.contains(text, "code=3"), "custom exit code")
	testing.expect(t, strings.contains(text, "custom debug visible"), "explicit Debug without env")
	testing.expect(t, !os.exists(fmt.tprintf("%s/logs/app.log", dir)), "default file not created")
	testing.expect(t, !os.exists(fmt.tprintf("%s/logs/fdm.log", dir)), "no app-specific file created")
	state.max_bytes = 300
	for n in 0 ..< 8 {
		log.infof("rotation filler line number %d with some padding text", n)
	}
	rotated := read_log(t, dir, "myapp.log.1")
	current := read_log(t, dir, "myapp.log")
	testing.expect(t, len(rotated) > 0, "custom rotated file exists")
	testing.expect(t, strings.contains(rotated, "rotation filler"), "old lines in custom rotated file")
	testing.expect(t, len(current) > 0 && !strings.contains(current, "number 0"), "current custom file after rotation")
}

@(test)
test_install_with_options_level_independent :: proc(t: ^testing.T) {
	dir, dok := test_dir(t, "lvl-info")
	if !dok {
		return
	}
	defer test_cleanup(dir)
	_ = os.set_env("FDM_LOG", "debug")
	defer _ = os.unset_env("FDM_LOG")
	options := Options{lowest_level = .Info, has_lowest_level = true}
	logger, state, iok := install_options_logger(t, dir, options)
	context.logger = logger
	if !iok {
		return
	}
	log.debugf("env debug must stay hidden")
	log.infof("explicit info shown")
	destroy(state)
	text := read_log(t, dir, "app.log")
	testing.expect(t, !strings.contains(text, "env debug must stay hidden"), "empty env_var: FDM_LOG not read")
	testing.expect(t, strings.contains(text, "explicit info shown"), "explicit Info shown")
	dir2, dok2 := test_dir(t, "lvl-default")
	if !dok2 {
		return
	}
	defer test_cleanup(dir2)
	logger2, state2, iok2 := install_with_options(dir2, false, {}, context.allocator)
	context.logger = logger2
	testing.expect(t, iok2, "zero Options installs")
	if !iok2 {
		return
	}
	defer destroy(state2)
	log.debugf("zero options debug hidden")
	log.infof("zero options info shown")
	text2 := read_log(t, dir2, "app.log")
	testing.expect(t, !strings.contains(text2, "zero options debug hidden"), "zero Options defaults to Info, not env")
	testing.expect(t, strings.contains(text2, "app["), "zero Options uses DEFAULT_LABEL")
}

@(test)
test_install_with_options_invalid_fails_clean :: proc(t: ^testing.T) {
	dir, dok := test_dir(t, "invalid")
	if !dok {
		return
	}
	defer test_cleanup(dir)
	bad_names := [?]string{"../evil.log", "a/b.log", "a\\b.log", "..", "a\x00b.log", "bad:name.log", "CON.log", "nul.log", "com\xc2\xb9.log"}
	for name in bad_names {
		_, st, ok := install_with_options(dir, false, Options{file_name = name}, context.allocator)
		testing.expect(t, !ok && st == nil, "invalid file name rejected")
		if st != nil {
			destroy(st)
		}
	}
	bad_labels := [?]string{"a\nb", "a[b]", "a\x00b", "a/b"}
	for label in bad_labels {
		_, st, ok := install_with_options(dir, false, Options{process_label = label}, context.allocator)
		testing.expect(t, !ok && st == nil, "invalid label rejected")
		if st != nil {
			destroy(st)
		}
	}
	bad_env_vars := [?]string{"BAD=NAME", "A B", "a\x00b", "a\nb"}
	for name in bad_env_vars {
		_, st, ok := install_with_options(dir, false, Options{env_var = name}, context.allocator)
		testing.expect(t, !ok && st == nil, "invalid env var name rejected")
		if st != nil {
			destroy(st)
		}
	}
	testing.expect(t, valid_env_var_name("FDM_LOG"), "valid env var name")
	testing.expect(t, valid_env_var_name("MYAPP_LOG"), "valid env var name")
	testing.expect(t, !valid_env_var_name(""), "empty name is not an explicit env var")
	testing.expect(t, !os.exists(fmt.tprintf("%s/evil.log", dir)), "traversal target not created")
	testing.expect(t, !os.exists(fmt.tprintf("%s/logs/app.log", dir)), "no log file from rejected installs")
}

@(test)
test_custom_label_is_cloned :: proc(t: ^testing.T) {
	dir, dok := test_dir(t, "cloned")
	if !dok {
		return
	}
	defer test_cleanup(dir)
	label_buf, berr := make([]byte, len("workerx"), context.allocator)
	if !testing.expect(t, berr == nil, "make label buf") {
		return
	}
	defer delete(label_buf, context.allocator)
	word := "workerx"
	for i in 0 ..< len(label_buf) {
		label_buf[i] = word[i]
	}
	_ = os.unset_env("FDM_LOG")
	logger, state, iok := install_with_options(dir, false, Options{file_name = "owned.log", process_label = string(label_buf)}, context.allocator)
	context.logger = logger
	if !iok {
		return
	}
	defer destroy(state)
	label_buf[0] = 'X'
	log.infof("owned label line")
	text := read_log(t, dir, "owned.log")
	testing.expect(t, strings.contains(text, "workerx["), "label cloned at install, caller mutation invisible")
	testing.expect(t, !strings.contains(text, "Xorkerx["), "borrowed label would show mutation")
}

@(test)
test_windows_device_names_rejected :: proc(t: ^testing.T) {
	bad := [?]string{"CON", "con", "CoN.log", "NUL.txt", "nul.log", "AUX", "aux.log", "PRN", "prn.txt", "COM0", "COM1", "com9.log", "LPT0.txt", "LPT9", "lPt3.log", "CON .log", "con  .txt", "COM1 .log", "com2   .log", "aux .log", "NUL.tar.gz", "COM\xc2\xb9", "com\xc2\xb9.log", "COM\xc2\xb2.txt", "lpt\xc2\xb3.log", "COM\xc2\xb9 .log"}
	for name in bad {
		testing.expect(t, is_windows_device_name(name), "device stem detected")
		testing.expect(t, !valid_file_name(name), "device name rejected")
	}
	good := [?]string{"console.log", "con1.log", "com10.log", "com.log", "lpt.log", "auxiliary.txt", "null.log", "prn2.log", "lpt10.txt", "co.log", "cm1.log", "com\xc2\xb9\x30.log", "com1\xc2\xb9.log", "com\xe2\x81\xb4.log", "lpt\xe2\x81\xb4.log", "com 1.log", "my con.log", "con-air.log"}
	for name in good {
		testing.expect(t, !is_windows_device_name(name), "near-miss is not a device name")
		testing.expect(t, valid_file_name(name), "near-miss accepted")
	}
}

@(test)
test_valid_file_name_utf8_controls_length :: proc(t: ^testing.T) {
	good_utf8 := [?]string{"caf\xc3\xa9.log", "\xe6\x97\xa5\xe6\x9c\xac.log", "a\xc2\xa9b.log"}
	for name in good_utf8 {
		testing.expect(t, valid_file_name(name), "valid UTF-8 accepted")
	}
	bad_utf8 := [?]string{"\xff.log", "\xc0\xaf.log", "a\x80.log", "a\xe2\x81.log", "caf\xc3.log", "\xed\xa0\x80.log", "a\xf4\x90\x80\x80.log"}
	for name in bad_utf8 {
		testing.expect(t, !valid_file_name(name), "invalid UTF-8 rejected")
	}
	bad_controls := [?]string{"a\x01b.log", "a\x1fb.log", "a\x7fb.log", "a\tb.log", "a\x0bb.log", "\xc2\x85control.log", "a\xc2\x80b.log", "a\xc2\x9fb.log"}
	for name in bad_controls {
		testing.expect(t, !valid_file_name(name), "control rune rejected")
	}
	exact: [FILE_NAME_MAX]byte
	for i in 0 ..< len(exact) {
		exact[i] = 'a'
	}
	testing.expect(t, valid_file_name(string(exact[:])), "exactly FILE_NAME_MAX accepted")
	exact_utf8: [FILE_NAME_MAX]byte
	for i in 0 ..< len(exact_utf8) - 2 {
		exact_utf8[i] = 'a'
	}
	exact_utf8[len(exact_utf8) - 2] = 0xc3
	exact_utf8[len(exact_utf8) - 1] = 0xa9
	testing.expect(t, valid_file_name(string(exact_utf8[:])), "FILE_NAME_MAX bytes ending in a 2-byte rune accepted")
	over_utf8: [FILE_NAME_MAX + 1]byte
	for i in 0 ..< len(over_utf8) - 2 {
		over_utf8[i] = 'a'
	}
	over_utf8[len(over_utf8) - 2] = 0xc3
	over_utf8[len(over_utf8) - 1] = 0xa9
	testing.expect(t, !valid_file_name(string(over_utf8[:])), "FILE_NAME_MAX-ascii-plus-UTF8 overlong rejected")
}

@(test)
test_checked_join_total :: proc(t: ^testing.T) {
	cases := [?]struct{dir_len, sep_len, name_len, suffix_len, want: int, ok: bool}{
		{0, 0, 3, 0, 3, true},
		{4, 1, 3, 2, 10, true},
		{4, 0, 3, 0, 7, true},
		{0, 0, 0, 0, 0, true},
		{max(int), 1, 0, 0, 0, false},
		{0, 0, max(int), 1, 0, false},
		{1, 1, max(int) - 1, 1, 0, false},
		{-1, 0, 0, 0, 0, false},
		{0, 0, 0, -1, 0, false},
	}
	for c in cases {
		got, gok := checked_join_total(c.dir_len, c.sep_len, c.name_len, c.suffix_len)
		testing.expect_value(t, gok, c.ok)
		if c.ok {
			testing.expect_value(t, got, c.want)
		}
	}
}

@(test)
test_join_owned_suffix_paths_preserved :: proc(t: ^testing.T) {
	cases := [?]struct{dir, name, suffix, want: string}{
		{"", "f.log", "", "f.log"},
		{"", "f.log", ".1", "f.log.1"},
		{"dir", "f.log", ".1", "dir/f.log.1"},
		{"dir///", "f.log", "", "dir/f.log"},
		{"dir/", "f.log", ".1", "dir/f.log.1"},
		{"/", "f.log", "", "//f.log"},
	}
	for c in cases {
		got, gerr := join_owned_suffix(c.dir, c.name, c.suffix, context.allocator)
		testing.expect(t, gerr == nil, "join_owned_suffix succeeds")
		testing.expect_value(t, got, c.want)
		testing.expect_value(t, len(got), len(c.want))
		delete(got, context.allocator)
	}
	joined, jerr := join_owned("data/logs", "app.log", context.allocator)
	testing.expect(t, jerr == nil, "join_owned succeeds")
	testing.expect_value(t, joined, "data/logs/app.log")
	delete(joined, context.allocator)
}

@(test)
test_default_options_no_fdm_name :: proc(t: ^testing.T) {
	dir, dok := test_dir(t, "default")
	if !dok {
		return
	}
	defer test_cleanup(dir)
	_ = os.set_env("FDM_LOG", "debug")
	defer _ = os.unset_env("FDM_LOG")
	logger, state, iok := install_with_options(dir, false, {}, context.allocator)
	context.logger = logger
	testing.expect(t, iok, "zero Options installs")
	if !iok {
		return
	}
	defer destroy(state)
	testing.expect_value(t, log_path(state), fmt.tprintf("%s/logs/%s", dir, DEFAULT_FILE_NAME))
	testing.expect(t, !strings.contains(log_path(state), "fdm"), "default path has no app-specific name")
	testing.expect_value(t, state_label(state), DEFAULT_LABEL)
	log.debugf("default debug hidden")
	log.infof("default info shown")
	text := read_log(t, dir, DEFAULT_FILE_NAME)
	testing.expect(t, !strings.contains(text, "default debug hidden"), "zero Options ignores env, stays Info")
	testing.expect(t, strings.contains(text, "default info shown"), "zero Options info shown")
	testing.expect(t, strings.contains(text, "app["), "zero Options uses default label")
	testing.expect(t, !os.exists(fmt.tprintf("%s/logs/fdm.log", dir)), "no legacy file created by default")
}

@(test)
test_fdm_options_reproduce_old_names :: proc(t: ^testing.T) {
	dir, dok := test_dir(t, "fdm-options")
	if !dok {
		return
	}
	defer test_cleanup(dir)
	options := Options{file_name = "fdm.log", process_label = "service", env_var = "FDM_LOG"}
	logger, state, iok := install_with_options(dir, false, options, context.allocator)
	context.logger = logger
	testing.expect(t, iok, "legacy-name options install")
	if !iok {
		return
	}
	defer destroy(state)
	testing.expect_value(t, log_path(state), fmt.tprintf("%s/logs/fdm.log", dir))
	testing.expect_value(t, state_label(state), "service")
	log.infof("legacy options info line")
	text := read_log(t, dir, "fdm.log")
	testing.expect(t, strings.contains(text, "legacy options info line"), "legacy file gets the line")
	testing.expect(t, strings.contains(text, "service["), "legacy label tag")
	state.max_bytes = 300
	for n in 0 ..< 8 {
		log.infof("legacy rotation filler line number %d with padding", n)
	}
	rotated := read_log(t, dir, "fdm.log.1")
	current := read_log(t, dir, "fdm.log")
	testing.expect(t, len(rotated) > 0, "rotated legacy file exists")
	testing.expect(t, strings.contains(rotated, "legacy rotation filler"), "old lines in legacy rotated file")
	testing.expect(t, len(current) > 0 && !strings.contains(current, "number 0"), "current legacy file after rotation")
}

@(test)
test_caller_env_var_name :: proc(t: ^testing.T) {
	dir, dok := test_dir(t, "caller-env")
	if !dok {
		return
	}
	defer test_cleanup(dir)
	_ = os.unset_env("MYAPP_LOG")
	_ = os.set_env("FDM_LOG", "debug")
	defer _ = os.unset_env("FDM_LOG")
	defer _ = os.unset_env("MYAPP_LOG")
	options := Options{file_name = "myapp.log", process_label = "worker", env_var = "MYAPP_LOG"}
	logger, state, iok := install_with_options(dir, false, options, context.allocator)
	context.logger = logger
	testing.expect(t, iok, "caller env options install")
	if !iok {
		return
	}
	log.debugf("caller env debug hidden")
	log.infof("caller env info shown")
	destroy(state)
	text := read_log(t, dir, "myapp.log")
	testing.expect(t, !strings.contains(text, "caller env debug hidden"), "FDM_LOG ignored when env_var names another variable")
	testing.expect(t, strings.contains(text, "caller env info shown"), "info shown without caller env")
	_ = os.set_env("MYAPP_LOG", "debug")
	logger2, state2, iok2 := install_with_options(dir, false, options, context.allocator)
	context.logger = logger2
	testing.expect(t, iok2, "caller env debug install")
	if !iok2 {
		return
	}
	log.debugf("caller env debug visible")
	destroy(state2)
	text2 := read_log(t, dir, "myapp.log")
	testing.expect(t, strings.contains(text2, "caller env debug visible"), "caller env debug enables Debug")
	explicit := Options{file_name = "myapp.log", process_label = "worker", env_var = "MYAPP_LOG", lowest_level = .Info, has_lowest_level = true}
	logger3, state3, iok3 := install_with_options(dir, false, explicit, context.allocator)
	context.logger = logger3
	testing.expect(t, iok3, "explicit level install")
	if !iok3 {
		return
	}
	log.debugf("explicit info hides env debug")
	destroy(state3)
	text3 := read_log(t, dir, "myapp.log")
	testing.expect(t, !strings.contains(text3, "explicit info hides env debug"), "explicit level wins over env var")
}
