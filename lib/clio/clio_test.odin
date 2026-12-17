#+build !freestanding
#+build !js
package clio
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
@(private)
Test_Env_Pair :: struct {
	key:   string,
	value: string,
}
@(private)
test_env_lookup :: proc(user_data: rawptr, key: string) -> (value: string, ok: bool) {
	if user_data == nil {
		return "", false
	}
	pairs := cast(^[]Test_Env_Pair)user_data
	for pair in pairs^ {
		if pair.key == key {
			return pair.value, true
		}
	}
	return "", false
}
@(private)
expect_kind :: proc(t: ^testing.T, err: Parse_Error, kind: Error_Kind) {
	testing.expectf(t, err.kind == kind, "got %v (%s), want %v", err.kind, err.message, kind)
}
@(private)
expect_token :: proc(t: ^testing.T, tok: Token, ok: bool, kind: Token_Kind, text: string) {
	testing.expect(t, ok)
	testing.expect_value(t, tok.kind, kind)
	testing.expect_value(t, tok.text, text)
}
@(private)
test_root_flags := [?]Flag{
	{name = "verbose", short = 'v', kind = .Count, help = "Increase verbosity", global = true},
	{name = "output", short = 'o', kind = .String, help = "Output path", value_name = "FILE"},
	{name = "port", short = 'p', kind = .Int, help = "Listen port", value_name = "PORT", default_value = "8080", env = "CLIO_TEST_PORT"},
	{name = "color", kind = .Bool, help = "Colorize output"},
	{name = "ratio", kind = .Float, help = "Scale ratio", default_value = "0.5"},
	{name = "limit", kind = .Uint, help = "Byte limit", default_value = "10"},
	{name = "mode", kind = .String, help = "Run mode", choices = []string{"fast", "slow"}, default_value = "fast"},
	{name = "include", short = 'I', kind = .String, help = "Include directory", multiple = true},
	{name = "token", kind = .String, help = "API token", env = "CLIO_TEST_TOKEN"},
	{name = "internal", kind = .Bool, help = "Internal switch", hidden = true},
}
@(private)
test_serve_flags := [?]Flag{
	{name = "host", kind = .String, help = "Bind address", default_value = "127.0.0.1", env = "CLIO_TEST_HOST"},
	{name = "daemon", short = 'd', kind = .Bool, help = "Run detached"},
}
@(private)
test_worker_flags := [?]Flag{
	{name = "threads", short = 't', kind = .Uint, help = "Worker threads", default_value = "2"},
}

@(private)
test_build_flags := [?]Flag{
	{name = "target", kind = .String, help = "Build target", choices = []string{"debug", "release"}, default_value = "debug"},
	{name = "jobs", short = 'j', kind = .Int, help = "Parallel jobs", default_value = "1"},
}

@(private)
test_worker_cmd := Command{name = "worker", about = "Run worker loop", flags = test_worker_flags[:]}
@(private)
test_serve_subs := [?]Command{test_worker_cmd}
@(private)
test_serve_cmd := Command{
	name        = "serve",
	about       = "Run server",
	flags       = test_serve_flags[:],
	aliases     = []string{"srv"},
	subcommands = test_serve_subs[:],
}
@(private)
test_build_cmd := Command{name = "build", about = "Build project", flags = test_build_flags[:], aliases = []string{"b"}}
@(private)
test_secret_cmd := Command{name = "secret", about = "Hidden command", hidden = true}
@(private)
test_root_subs := [?]Command{test_serve_cmd, test_build_cmd, test_secret_cmd}
@(private)
test_root_cmd := Command{
	name        = "testcli",
	version     = "1.2.3",
	about       = "Test CLI",
	flags       = test_root_flags[:],
	subcommands = test_root_subs[:],
}

@(test)
test_lexer_basics :: proc(t: ^testing.T) {
	args := []string{"-abc", "-ofile", "-p", "8080", "--long=val", "--other", "x", "--no-color", "-", "-1", "-3.14", "-1e-9", "--", "-z", "--", ""}
	lex := lexer_init(args)
	tok, ok := lexer_next(&lex)
	expect_token(t, tok, ok, .Short, "a")
	tok, ok = lexer_next(&lex)
	expect_token(t, tok, ok, .Short, "b")
	tok, ok = lexer_next(&lex)
	expect_token(t, tok, ok, .Short, "c")
	tok, ok = lexer_next(&lex)
	expect_token(t, tok, ok, .Short, "o")
	value, vok := lexer_take_value(&lex)
	testing.expect(t, vok && value == "file")
	tok, ok = lexer_next(&lex)
	expect_token(t, tok, ok, .Short, "p")
	value, vok = lexer_take_value(&lex)
	testing.expect(t, vok && value == "8080")
	tok, ok = lexer_next(&lex)
	expect_token(t, tok, ok, .Long, "long")
	testing.expect(t, tok.has_value && tok.value == "val")
	value, vok = lexer_take_value(&lex)
	testing.expect(t, vok && value == "val")
	tok, ok = lexer_next(&lex)
	expect_token(t, tok, ok, .Long, "other")
	testing.expect(t, !tok.has_value)
	value, vok = lexer_take_value(&lex)
	testing.expect(t, vok && value == "x")
	tok, ok = lexer_next(&lex)
	expect_token(t, tok, ok, .Long, "no-color")
	for want in ([]string{"-", "-1", "-3.14", "-1e-9", "-z", "--", ""}) {
		tok, ok = lexer_next(&lex)
		expect_token(t, tok, ok, .Value, want)
	}
	_, ok = lexer_next(&lex)
	testing.expect(t, !ok)
	lex = lexer_init([]string{"-o=file"})
	tok, _ = lexer_next(&lex)
	expect_token(t, tok, true, .Short, "o")
	value, vok = lexer_take_value(&lex)
	testing.expect(t, vok && value == "file")
	lex = lexer_init([]string{"--empty="})
	tok, _ = lexer_next(&lex)
	testing.expect(t, tok.kind == .Long && tok.has_value && tok.text == "empty" && tok.value == "")
	value, vok = lexer_take_value(&lex)
	testing.expect(t, vok && value == "")
	_, vok = lexer_take_value(&lex)
	testing.expect(t, !vok)
	lex = lexer_init([]string{"--"})
	_, ok = lexer_next(&lex)
	testing.expect(t, !ok)
	lex = lexer_init([]string{"-o", "--"})
	tok, _ = lexer_next(&lex)
	testing.expect_value(t, tok.text, "o")
	value, vok = lexer_take_value(&lex)
	testing.expect(t, vok && value == "--")
}

@(test)
test_lexer_zero_alloc :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	args := []string{"-abc", "-ofile", "-p", "8080", "--long=val", "--", "pos", "-1"}
	lex := lexer_init(args)
	shorts, values := 0, 0
	for {
		tok, ok := lexer_next(&lex)
		if !ok {
			break
		}
		switch tok.kind {
		case .Short:
			shorts += 1
			if tok.text == "o" || tok.text == "p" {
				if _, got := lexer_take_value(&lex); got {
					values += 1
				}
			}
		case .Long:
			if _, got := lexer_take_value(&lex); got {
				values += 1
			}
		case .Value:
			values += 1
		case .End:
		}
	}
	context.allocator = old
	testing.expect_value(t, shorts, 5)
	testing.expect_value(t, values, 5)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_parse_basic_subcommands_and_globals :: proc(t: ^testing.T) {
	args := []string{"-vv", "--color", "--port=9090", "--ratio", "2.5", "--limit", "7", "--token", "cli-token", "serve", "--host", "0.0.0.0", "-v", "--daemon"}
	res, err := parse_command(&test_root_cmd, args)
	defer match_destroy(&res)
	expect_kind(t, err, .None)
	testing.expect_value(t, match_count(&res, "verbose"), 3)
	testing.expect(t, match_bool(&res, "color"))
	port, pok := match_int(&res, "port")
	testing.expect(t, pok && port == 9090)
	ratio, rok := match_float(&res, "ratio")
	testing.expect(t, rok && ratio == 2.5)
	limit, lok := match_uint(&res, "limit")
	testing.expect(t, lok && limit == 7)
	token, tok_ok := match_string(&res, "token")
	testing.expect(t, tok_ok && token == "cli-token")
	host, hok := match_string(&res, "host")
	testing.expect(t, hok && host == "0.0.0.0")
	testing.expect(t, match_bool(&res, "daemon"))
	mode, mok := match_string(&res, "mode")
	testing.expect(t, mok && mode == "fast")
	sub, sok := match_subcommand(&res)
	testing.expect(t, sok && sub == "serve")
	testing.expect_value(t, res.command.name, "serve")

	args2 := []string{"serve", "worker", "--threads", "4", "-v"}
	res2, err2 := parse_command(&test_root_cmd, args2)
	defer match_destroy(&res2)
	expect_kind(t, err2, .None)
	sub2, sok2 := match_subcommand(&res2)
	testing.expect(t, sok2 && sub2 == "worker")
	threads, thok := match_uint(&res2, "threads")
	testing.expect(t, thok && threads == 4)
	testing.expect_value(t, match_count(&res2, "verbose"), 1)
	testing.expect_value(t, res2.command.name, "worker")

	_, bad_err := parse_command(&test_root_cmd, []string{"serve", "--color"})
	expect_kind(t, bad_err, .Unknown_Flag)
	testing.expect_value(t, bad_err.name, "color")
}

@(test)
test_parse_positionals_choices_and_sentinels :: proc(t: ^testing.T) {
	pos := [?]Positional{
		{name = "input", kind = .String, help = "Input file", required = true},
		{name = "scale", kind = .Float, help = "Scale factor", default_value = "1.5", required = false},
		{name = "rest", kind = .String, help = "Remaining args", required = false, multiple = true},
	}
	pflags := [?]Flag{
		{name = "mode", kind = .String, choices = []string{"fast", "slow"}, default_value = "fast"},
		{name = "color", kind = .Bool},
	}
	cmd := Command{name = "poscmd", flags = pflags[:], positionals = pos[:]}
	res, err := parse_command(&cmd, []string{"file.txt", "2.5", "a", "b"})
	defer match_destroy(&res)
	expect_kind(t, err, .None)
	input, iok := match_positional(&res, "input")
	testing.expect(t, iok && input == "file.txt")
	scale, sok := match_positional(&res, "scale")
	testing.expect(t, sok && scale == "2.5")
	rest, rok := match_positional(&res, "rest")
	testing.expect(t, rok && rest == "a")
	testing.expect_value(t, len(match_positionals(&res)), 4)

	missing_res, missing_err := parse_command(&cmd, []string{})
	defer match_destroy(&missing_res)
	expect_kind(t, missing_err, .Missing_Required)
	testing.expect_value(t, missing_err.name, "input")
	bad_choice_res, bad_choice := parse_command(&cmd, []string{"--mode", "slo", "in"})
	defer match_destroy(&bad_choice_res)
	expect_kind(t, bad_choice, .Invalid_Choice)
	testing.expect(t, bad_choice.name == "mode" && bad_choice.suggestion == "slow")
	bad_num_res, bad_num := parse_command(&cmd, []string{"in", "nope"})
	defer match_destroy(&bad_num_res)
	expect_kind(t, bad_num, .Invalid_Value)
	testing.expect_value(t, bad_num.name, "scale")
	dash_res, dash_err := parse_command(&cmd, []string{"--", "--mode"})
	defer match_destroy(&dash_res)
	expect_kind(t, dash_err, .None)
	val, vok := match_positional(&dash_res, "input")
	testing.expect(t, vok && val == "--mode")

	int_pos := [?]Positional{{name = "delta", kind = .Int, required = true}}
	int_cmd := Command{name = "num", positionals = int_pos[:]}
	neg_res, neg_err := parse_command(&int_cmd, []string{"-3.5"})
	defer match_destroy(&neg_res)
	expect_kind(t, neg_err, .Invalid_Value)
	neg_res2, neg_err2 := parse_command(&int_cmd, []string{"-5"})
	defer match_destroy(&neg_res2)
	expect_kind(t, neg_err2, .None)
	delta, dok := match_positional(&neg_res2, "delta")
	testing.expect(t, dok && delta == "-5")

	single_pos := [?]Positional{{name = "only", kind = .String, required = true}}
	single_cmd := Command{name = "one", positionals = single_pos[:]}
	extra_res, extra_err := parse_command(&single_cmd, []string{"a", "b"})
	defer match_destroy(&extra_res)
	expect_kind(t, extra_err, .Unexpected_Positional)
}

@(test)
test_parse_env_required_defaults :: proc(t: ^testing.T) {
	flags := [?]Flag{
		{name = "port", kind = .Int, env = "CLIO_TEST_PORT", default_value = "8080"},
		{name = "token", kind = .String, env = "CLIO_TEST_TOKEN", required = true},
		{name = "host", kind = .String, env = "CLIO_TEST_HOST", default_value = "localhost"},
	}
	cmd := Command{name = "envcmd", flags = flags[:]}
	pairs := [?]Test_Env_Pair{{"CLIO_TEST_PORT", "9090"}, {"CLIO_TEST_TOKEN", "envtok"}, {"CLIO_TEST_HOST", "envhost"}}
	pairs_slice := pairs[:]
	res, err := parse_command(&cmd, []string{}, test_env_lookup, rawptr(&pairs_slice))
	defer match_destroy(&res)
	expect_kind(t, err, .None)
	port, pok := match_int(&res, "port")
	testing.expect(t, pok && port == 9090)
	token, tok := match_string(&res, "token")
	testing.expect(t, tok && token == "envtok")
	host, hok := match_string(&res, "host")
	testing.expect(t, hok && host == "envhost")
	testing.expect(t, res.values[0].from_env)
	explicit := []string{"--port", "1234", "--token", "cli"}
	res2, err2 := parse_command(&cmd, explicit, test_env_lookup, rawptr(&pairs_slice))
	defer match_destroy(&res2)
	expect_kind(t, err2, .None)
	port2, _ := match_int(&res2, "port")
	testing.expect_value(t, port2, i64(1234))
	token2, _ := match_string(&res2, "token")
	testing.expect_value(t, token2, "cli")
	host2, _ := match_string(&res2, "host")
	testing.expect_value(t, host2, "envhost")

	no_token := [?]Test_Env_Pair{{"CLIO_TEST_PORT", "9090"}}
	no_token_slice := no_token[:]
	_, missing := parse_command(&cmd, []string{}, test_env_lookup, rawptr(&no_token_slice))
	expect_kind(t, missing, .Missing_Required)
	testing.expect_value(t, missing.name, "token")
	bad_env := [?]Test_Env_Pair{{"CLIO_TEST_PORT", "oops"}, {"CLIO_TEST_TOKEN", "x"}}
	bad_env_slice := bad_env[:]
	_, bad := parse_command(&cmd, []string{}, test_env_lookup, rawptr(&bad_env_slice))
	expect_kind(t, bad, .Invalid_Value)
	testing.expect(t, bad.name == "port" && bad.value == "oops" && bad.message == "invalid environment value")
	empty_env := [?]Test_Env_Pair{{"CLIO_TEST_TOKEN", "x"}}
	empty_slice := empty_env[:]
	default_res, default_err := parse_command(&cmd, []string{}, test_env_lookup, rawptr(&empty_slice))
	defer match_destroy(&default_res)
	expect_kind(t, default_err, .None)
	port3, _ := match_int(&default_res, "port")
	testing.expect_value(t, port3, i64(8080))
	host3, _ := match_string(&default_res, "host")
	testing.expect_value(t, host3, "localhost")
}

@(test)
test_parse_errors_suggestions_and_info_requests :: proc(t: ^testing.T) {
	cases := []struct {
		args:       []string,
		kind:       Error_Kind,
		name:       string,
		value:      string,
		suggestion: string,
	}{
		{[]string{"--prot"}, .Unknown_Flag, "prot", "", "port"},
		{[]string{"--vrebose"}, .Unknown_Flag, "vrebose", "", "verbose"},
		{[]string{"-z"}, .Unknown_Flag, "z", "", ""},
		{[]string{"serv"}, .Unknown_Subcommand, "serv", "", "serve"},
		{[]string{"--port"}, .Missing_Value, "port", "", ""},
		{[]string{"--port", "abc"}, .Invalid_Value, "port", "abc", ""},
		{[]string{"--color=true"}, .Too_Many_Values, "color", "true", ""},
		{[]string{"--verbose=3"}, .Too_Many_Values, "verbose", "3", ""},
		{[]string{"--help"}, .Help_Requested, "testcli", "", ""},
		{[]string{"-h"}, .Help_Requested, "testcli", "", ""},
		{[]string{"--version"}, .Version_Requested, "testcli", "1.2.3", ""},
		{[]string{"-V"}, .Version_Requested, "testcli", "1.2.3", ""},
		{[]string{"serve", "--help"}, .Help_Requested, "serve", "", ""},
	}
	for c in cases {
		res, err := parse_command(&test_root_cmd, c.args)
		defer match_destroy(&res)
		expect_kind(t, err, c.kind)
		testing.expect_value(t, err.name, c.name)
		testing.expect_value(t, err.value, c.value)
		testing.expect_value(t, err.suggestion, c.suggestion)
		testing.expect_value(t, res.command != nil, true)
		if c.kind == .Help_Requested && c.name == "serve" {
			testing.expect_value(t, res.command.name, "serve")
		}
	}
	bool_res, bool_err := parse_command(&test_root_cmd, []string{"--color", "--no-color"})
	defer match_destroy(&bool_res)
	expect_kind(t, bool_err, .None)
	testing.expect(t, !match_bool(&bool_res, "color") && bool_res.values[3].present)
	ver_res, ver_err := parse_command(&test_root_cmd, []string{"serve", "worker", "--version"})
	defer match_destroy(&ver_res)
	expect_kind(t, ver_err, .Version_Requested)
	testing.expect(t, ver_err.name == "worker" && ver_err.value == "1.2.3")
	missing_pos := [?]Positional{{name = "file", kind = .String, required = true}}
	pos_cmd := Command{name = "p", positionals = missing_pos[:]}
	_, pos_err := parse_command(&pos_cmd, []string{})
	expect_kind(t, pos_err, .Missing_Required)
}

@(test)
test_parse_multiple_and_zero_alloc_into :: proc(t: ^testing.T) {
	flags := [?]Flag{
		{name = "verbose", short = 'v', kind = .Count, help = "Verbose"},
		{name = "include", short = 'I', kind = .String, multiple = true},
		{name = "port", short = 'p', kind = .Int, default_value = "8080"},
		{name = "host", kind = .String, env = "CLIO_TEST_HOST", default_value = "localhost"},
	}
	pos := [?]Positional{{name = "input", kind = .String, required = true}}
	cmd := Command{name = "multi", flags = flags[:], positionals = pos[:]}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	many := []string{"-I", "a", "-I", "b", "-I", "c", "-I", "d", "-I", "e", "-I", "f", "file"}
	mres, merr := parse_command(&cmd, many, nil, nil, alloc)
	expect_kind(t, merr, .None)
	incs := match_strings(&mres, "include")
	testing.expect_value(t, len(incs), 6)
	if len(incs) == 6 {
		testing.expect(t, incs[0] == "a" && incs[5] == "f")
	}
	match_destroy(&mres)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	err_res, err_res_err := parse_command(&cmd, []string{"--port", "bad", "file"}, nil, nil, alloc)
	expect_kind(t, err_res_err, .Invalid_Value)
	match_destroy(&err_res)
	help_res, help_err := parse_command(&cmd, []string{"--help"}, nil, nil, alloc)
	expect_kind(t, help_err, .Help_Requested)
	match_destroy(&help_res)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)

	old := context.allocator
	context.allocator = alloc
	pairs := [?]Test_Env_Pair{{"CLIO_TEST_HOST", "zero-host"}}
	pairs_slice := pairs[:]
	slots: [8]Match_Value
	pos_buf: [8]string
	args := []string{"-vvv", "-I", "one", "--include=two", "--port", "9000", "file.txt"}
	zres, zerr := parse_command_into(&cmd, args, slots[:], pos_buf[:], test_env_lookup, rawptr(&pairs_slice))
	expect_kind(t, zerr, .None)
	testing.expect_value(t, match_count(&zres, "verbose"), 3)
	zincs := match_strings(&zres, "include")
	testing.expect_value(t, len(zincs), 2)
	if len(zincs) == 2 {
		testing.expect(t, zincs[0] == "one" && zincs[1] == "two")
	}
	zport, zpok := match_int(&zres, "port")
	testing.expect(t, zpok && zport == 9000)
	zhost, zhok := match_string(&zres, "host")
	testing.expect(t, zhok && zhost == "zero-host")
	zinput, ziok := match_positional(&zres, "input")
	testing.expect(t, ziok && zinput == "file.txt")
	match_destroy(&zres)
	context.allocator = old
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	too_many := []string{"-I", "a", "-I", "b", "-I", "c", "-I", "d", "-I", "e", "file"}
	_, tmerr := parse_command_into(&cmd, too_many, slots[:], pos_buf[:])
	expect_kind(t, tmerr, .Out_Of_Memory)
}

@(test)
test_help_output :: proc(t: ^testing.T) {
	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	write_help(&sb, &test_root_cmd)
	text := strings.to_string(sb)
	wants := [?]string{
		"testcli 1.2.3 - Test CLI\n\nUsage: testcli [OPTIONS] [SUBCOMMAND]\n",
		"Options:\n", "  -h, --help", "Show help", "  -V, --version", "Show version",
		"-v, --verbose", "Increase verbosity", "-o, --output <FILE>", "Output path",
		"-p, --port <PORT>", "Listen port [default: 8080] [env: CLIO_TEST_PORT]",
		"--mode", "[choices: fast, slow]", "-I, --include <VALUE>...",
		"Commands:\n", "serve", "Run server", "build", "Build project",
	}
	for want in wants {
		testing.expectf(t, strings.contains(text, want), "help missing %q\ntext:\n%s", want, text)
	}
	testing.expect(t, !strings.contains(text, "secret") && !strings.contains(text, "internal"))
	sb2 := strings.builder_make()
	defer strings.builder_destroy(&sb2)
	write_help(&sb2, &test_root_cmd)
	testing.expect_value(t, strings.to_string(sb2), text)
	sub_builder := strings.builder_make()
	defer strings.builder_destroy(&sub_builder)
	write_help(&sub_builder, &test_root_cmd.subcommands[0], []string{"testcli", "serve"})
	sub_text := strings.to_string(sub_builder)
	testing.expect(t, strings.contains(sub_text, "Usage: testcli serve [OPTIONS] [SUBCOMMAND]"))
	testing.expect(t, strings.contains(sub_text, "--host") && strings.contains(sub_text, "worker") && strings.contains(sub_text, "Run worker loop"))
	pos := [?]Positional{
		{name = "input", kind = .String, help = "Input file", required = true},
		{name = "rest", kind = .String, help = "Extra values", required = false, multiple = true},
	}
	pos_cmd := Command{name = "poscli", positionals = pos[:]}
	pos_builder := strings.builder_make()
	defer strings.builder_destroy(&pos_builder)
	write_help(&pos_builder, &pos_cmd)
	pos_text := strings.to_string(pos_builder)
	testing.expect(t, strings.contains(pos_text, "Arguments:\n"))
	testing.expect(t, strings.contains(pos_text, "<input>") && strings.contains(pos_text, "[rest]...") && strings.contains(pos_text, "Input file"))
}

@(test)
test_completions_all_shells :: proc(t: ^testing.T) {
	for shell in ([]Shell{.Bash, .Zsh, .Fish, .PowerShell}) {
		sb := strings.builder_make()
		defer strings.builder_destroy(&sb)
		write_completions(&sb, &test_root_cmd, shell)
		text := strings.to_string(sb)
		testing.expectf(t, len(text) > 0 && strings.contains(text, "testcli"), "shell %v", shell)
		testing.expectf(t, strings.contains(text, "serve") && strings.contains(text, "build"), "shell %v", shell)
		testing.expectf(t, strings.contains(text, "port"), "shell %v", shell)
		testing.expect(t, !strings.contains(text, "secret") && !strings.contains(text, "internal"))
		switch shell {
		case .Bash:
			testing.expect(t, strings.contains(text, "complete -F _testcli_complete") && strings.contains(text, "compgen -W"))
		case .Zsh:
			testing.expect(t, strings.contains(text, "#compdef testcli") && strings.contains(text, "_arguments") && strings.contains(text, "compdef _testcli"))
		case .Fish:
			testing.expect(t, strings.contains(text, "complete -c 'testcli'") && strings.contains(text, "-l port") && strings.contains(text, "__fish_use_subcommand"))
		case .PowerShell:
			testing.expect(t, strings.contains(text, "Register-ArgumentCompleter") && strings.contains(text, "CompletionResult") && strings.contains(text, "'--port'"))
		}
		sb2 := strings.builder_make()
		defer strings.builder_destroy(&sb2)
		write_completions(&sb2, &test_root_cmd, shell)
		testing.expect_value(t, strings.to_string(sb2), text)
	}
}

@(test)
test_os_env_lookup :: proc(t: ^testing.T) {
	key := "ONAZ_CLIO_TEST_ENV_PORT"
	_ = os.unset_env(key)
	defer _ = os.unset_env(key)
	testing.expect(t, os.set_env(key, "4242") == nil)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	ctx: Os_Env_Context
	os_env_context_init(&ctx, alloc)
	defer os_env_context_destroy(&ctx)
	flags := [?]Flag{{name = "port", kind = .Int, env = key}}
	cmd := Command{name = "oscli", flags = flags[:]}
	res, err := parse_command(&cmd, []string{}, os_env_lookup, rawptr(&ctx), alloc)
	defer match_destroy(&res)
	expect_kind(t, err, .None)
	port, pok := match_int(&res, "port")
	testing.expect(t, pok && port == 4242)
	match_destroy(&res)
	os_env_context_destroy(&ctx)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
