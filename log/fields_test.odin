package applog

import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:testing"

@(test)
test_json_lines_format_and_fields :: proc(t: ^testing.T) {
	dir, dok := test_dir(t, "json")
	if !dok {
		return
	}
	defer test_cleanup(dir)
	options := Options{file_name = "json.log", process_label = "svc", format = .Json_Lines, lowest_level = .Debug, has_lowest_level = true}
	logger, state, iok := install_options_logger(t, dir, options)
	context.logger = logger
	if !iok {
		return
	}
	defer destroy(state)
	write_start(state)
	info_fields(state, "say \"hi\"\nnext", {field_str("file", "a b.bin"), field_i64("size", -42), field_u64("id", 7), field_f64("ratio", 1.5), field_bool("ok", true), field_f64("bad", transmute(f64)u64(0x7ff0000000000000))})
	log.infof("plain core message")
	write_exit(state, 2)
	text := read_log(t, dir, "json.log")
	testing.expect(t, strings.count(text, "\n") == 4, "one JSON object per physical line")
	testing.expect(t, strings.contains(text, "{\"ts\":\"20"), "json ts member")
	testing.expect(t, strings.contains(text, "\"level\":\"INFO\""), "json level member")
	testing.expect(t, strings.contains(text, "\"process\":\"svc\""), "json process member")
	testing.expect(t, strings.contains(text, "\"pid\":"), "json pid member")
	testing.expect(t, strings.contains(text, "\"component\":\"fields_test\""), "json component member")
	testing.expect(t, strings.contains(text, "\"message\":\"say \\\"hi\\\"\\nnext\""), "json message escaped")
	testing.expect(t, strings.contains(text, "\"file\":\"a b.bin\""), "json string field")
	testing.expect(t, strings.contains(text, "\"size\":-42"), "json i64 field")
	testing.expect(t, strings.contains(text, "\"id\":7"), "json u64 field")
	testing.expect(t, strings.contains(text, "\"ratio\":1.5"), "json f64 field")
	testing.expect(t, strings.contains(text, "\"ok\":true"), "json bool field")
	testing.expect(t, strings.contains(text, "\"bad\":null"), "json non-finite f64 is null")
	testing.expect(t, strings.contains(text, "\"message\":\"plain core message\""), "core:log line is json too")
	testing.expect(t, strings.contains(text, "=== start svc pid="), "start line message in json")
	testing.expect(t, strings.contains(text, "=== exit svc pid="), "exit line message in json")
}

@(test)
test_text_fields :: proc(t: ^testing.T) {
	dir, dok := test_dir(t, "textfields")
	if !dok {
		return
	}
	defer test_cleanup(dir)
	logger, state, iok := install_options_logger(t, dir, Options{file_name = "tf.log", process_label = "svc"})
	context.logger = logger
	if !iok {
		return
	}
	defer destroy(state)
	info_fields(state, "download done", {field_str("file", "a b.bin"), field_i64("size", 42), field_u64("id", 7), field_f64("ratio", 1.5), field_bool("ok", false), field_str("bad key", "x"), field_str("", "y"), field_str("plain", "name.bin")})
	text := read_log(t, dir, "tf.log")
	testing.expect(t, strings.count(text, "\n") == 1, "one physical line")
	testing.expect(t, strings.contains(text, "download done file=\"a b.bin\" size=42 id=7 ratio=1.5 ok=false plain=name.bin"), "text fields appended in order")
	testing.expect(t, !strings.contains(text, "bad key"), "key with space skipped in text")
	testing.expect(t, !strings.contains(text, "y"), "empty key skipped")
}

@(test)
test_fields_level_filter :: proc(t: ^testing.T) {
	dir, dok := test_dir(t, "fieldlvl")
	if !dok {
		return
	}
	defer test_cleanup(dir)
	logger, state, iok := install_options_logger(t, dir, Options{file_name = "lvl.log"})
	context.logger = logger
	if !iok {
		return
	}
	debug_fields(state, "hidden debug field", {field_i64("n", 1)})
	info_fields(state, "shown info field", {field_i64("n", 2)})
	destroy(state)
	text := read_log(t, dir, "lvl.log")
	testing.expect(t, !strings.contains(text, "hidden debug field"), "debug_fields filtered at Info")
	testing.expect(t, strings.contains(text, "shown info field n=2"), "info_fields shown with field")
	logger2, state2, iok2 := install_options_logger(t, dir, Options{file_name = "lvl.log", lowest_level = .Debug, has_lowest_level = true})
	context.logger = logger2
	if !iok2 {
		return
	}
	defer destroy(state2)
	debug_fields(state2, "visible debug field", {field_i64("n", 3)})
	text2 := read_log(t, dir, "lvl.log")
	testing.expect(t, strings.contains(text2, "visible debug field n=3"), "debug_fields shown at Debug")
}

@(test)
test_multiple_outputs_file_and_stderr :: proc(t: ^testing.T) {
	dir, dok := test_dir(t, "multiout")
	if !dok {
		return
	}
	defer test_cleanup(dir)
	err_path := fmt.tprintf("%s/stderr.txt", dir)
	handle, herr := os.open(err_path, {.Write, .Create, .Trunc}, os.Permissions_Default_File)
	if !testing.expect(t, herr == nil, "open stderr capture file") {
		return
	}
	options := Options{file_name = "multi.log", process_label = "svc", outputs = {output_file(.Text), output_stderr(.Json_Lines)}}
	logger, state, iok := install_options_logger(t, dir, options)
	context.logger = logger
	if !iok {
		_ = os.close(handle)
		return
	}
	defer destroy(state)
	saved := os.stderr
	os.stderr = handle
	info_fields(state, "both places", {field_str("where", "here")})
	_ = os.close(handle)
	os.stderr = saved
	file_text := read_log(t, dir, "multi.log")
	testing.expect(t, strings.contains(file_text, "both places where=here"), "text line in file output")
	data, rerr := os.read_entire_file(err_path, context.temp_allocator)
	if testing.expect(t, rerr == nil, "read stderr capture") {
		err_text := string(data)
		testing.expect(t, strings.contains(err_text, "\"message\":\"both places\""), "json line in stderr output")
		testing.expect(t, strings.contains(err_text, "\"where\":\"here\""), "json field in stderr output")
		testing.expect(t, !strings.contains(err_text, "where=here"), "stderr output is json, not text")
	}
}

@(test)
test_multiple_backups_kept :: proc(t: ^testing.T) {
	dir, dok := test_dir(t, "backups")
	if !dok {
		return
	}
	defer test_cleanup(dir)
	options := Options{file_name = "bak.log", process_label = "svc", max_backups = 3, max_bytes = 300}
	logger, state, iok := install_options_logger(t, dir, options)
	context.logger = logger
	if !iok {
		return
	}
	defer destroy(state)
	for n in 0 ..< 24 {
		log.infof("backup filler line number %d with some padding text", n)
	}
	current := read_log(t, dir, "bak.log")
	b1 := read_log(t, dir, "bak.log.1")
	b2 := read_log(t, dir, "bak.log.2")
	b3 := read_log(t, dir, "bak.log.3")
	testing.expect(t, len(current) > 0 && len(b1) > 0 && len(b2) > 0 && len(b3) > 0, "current plus three backups kept")
	testing.expect(t, !os.exists(fmt.tprintf("%s/logs/bak.log.4", dir)), "fourth backup not kept")
	testing.expect(t, !strings.contains(current, "number 0") && !strings.contains(b1, "number 0"), "oldest lines rotated out of current and .1")
	testing.expect(t, strings.contains(b3, "backup filler"), "oldest kept backup holds older lines")
}

@(test)
test_invalid_new_options_rejected :: proc(t: ^testing.T) {
	dir, dok := test_dir(t, "badnew")
	if !dok {
		return
	}
	defer test_cleanup(dir)
	bad_options := [?]Options{
		{max_backups = -1},
		{max_backups = MAX_BACKUPS + 1},
		{max_bytes = -1},
		{outputs = {Output{kind = cast(Output_Kind)99}}},
		{outputs = {Output{kind = .File, format = cast(Line_Format)99, has_format = true}}},
	}
	for options in bad_options {
		_, st, ok := install_with_options(dir, false, options, context.allocator)
		testing.expect(t, !ok && st == nil, "invalid new option rejected")
		if st != nil {
			destroy(st)
		}
	}
	testing.expect(t, !os.exists(fmt.tprintf("%s/logs/app.log", dir)), "no log file from rejected installs")
}

@(test)
test_default_outputs_unchanged :: proc(t: ^testing.T) {
	dir, dok := test_dir(t, "defout")
	if !dok {
		return
	}
	defer test_cleanup(dir)
	logger, state, iok := install_options_logger(t, dir, Options{file_name = "def.log", process_label = "svc"})
	context.logger = logger
	if !iok {
		return
	}
	defer destroy(state)
	testing.expect_value(t, len(state.outputs), 1)
	testing.expect_value(t, state.max_backups, DEFAULT_BACKUPS)
	testing.expect_value(t, state.outputs[0].kind, Output_Kind.File)
	log.infof("legacy shape")
	text := read_log(t, dir, "def.log")
	testing.expect(t, strings.contains(text, "svc["), "legacy text prefix unchanged")
	testing.expect(t, strings.contains(text, ": legacy shape"), "legacy colon message unchanged")
}
