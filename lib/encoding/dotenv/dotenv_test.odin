#+build !freestanding
#+build !js
package dotenv

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"

@(private)
expect_parse_error :: proc(t: ^testing.T, err: Parse_Error, kind: Error_Kind, line, column: int) {
	testing.expect_value(t, err.kind, kind)
	if kind != .None {
		testing.expect_value(t, err.line, line)
		testing.expect_value(t, err.column, column)
	}
}

@(private)
expect_doc_value :: proc(t: ^testing.T, doc: ^Document, key, expected: string) {
	value, ok := get(doc, key)
	testing.expectf(t, ok, "missing key %s", key)
	testing.expectf(t, value == expected, "%s: got %q, want %q", key, value, expected)
}

@(private)
lookup_from_array :: proc(user_data: rawptr, key: string) -> (string, bool) {
	entries := (^[dynamic]Entry)(user_data)
	if entries == nil {
		return "", false
	}
	for entry in entries^ {
		if entry.key == key {
			return entry.value, true
		}
	}
	return "", false
}

@(test)
test_dotenv_grammar_and_styles :: proc(t: ^testing.T) {
	src := "\xEF\xBB\xBF# comment\r\n" +
		"\r\n" +
		"BASIC=value\r\n" +
		"SPACED =  spaced value  \r\n" +
		"export EXPORTED=yes\n" +
		"export\tTABBED=1\n" +
		"export = eqkey\n" +
		"SINGLE=' literal $HOME \\n # not comment '\n" +
		"DOUBLE=\"line1\\nline2\\t\\\"q\\\" \\\\ \\$ \\b\\f\\v \\u0041 \\u00e9\"\n" +
		"BACKTICK=`raw $NOT \\n base#x`\n" +
		"UNQUOTED_TRIMMED =  hello world  # trailing comment\r\n" +
		"HAS_HASH=https://x#y\r\n" +
		"EMPTY=\r\n" +
		"EMPTY_COMMENT= # nothing\r\n" +
		"HASH_START=#value\r\n"
	doc, err := parse_string(src)
	defer document_destroy(&doc)
	expect_parse_error(t, err, .None, 0, 0)
	value, ok := get(&doc, "BASIC")
	testing.expect(t, ok && value == "value")
	value, ok = get(&doc, "SPACED")
	testing.expect(t, ok && value == "spaced value")
	value, ok = get(&doc, "EXPORTED")
	testing.expect(t, ok && value == "yes")
	value, ok = get(&doc, "TABBED")
	testing.expect(t, ok && value == "1")
	value, ok = get(&doc, "export")
	testing.expect(t, ok && value == "eqkey")
	testing.expect_value(t, len(entries(&doc)), 13)
	testing.expect_value(t, entries(&doc)[0].line, 3)

	single, _ := get(&doc, "SINGLE")
	testing.expect_value(t, single, ` literal $HOME \n # not comment `)
	double, _ := get(&doc, "DOUBLE")
	testing.expect_value(t, double, "line1\nline2\t\"q\" \\ $ \b\f\v A \u00e9")
	backtick, _ := get(&doc, "BACKTICK")
	testing.expect_value(t, backtick, `raw $NOT \n base#x`)
	unquoted, _ := get(&doc, "UNQUOTED_TRIMMED")
	testing.expect_value(t, unquoted, "hello world")
	hash, _ := get(&doc, "HAS_HASH")
	testing.expect_value(t, hash, "https://x#y")
	empty, empty_ok := get(&doc, "EMPTY")
	testing.expect(t, empty_ok && empty == "")
	empty_comment, ec_ok := get(&doc, "EMPTY_COMMENT")
	testing.expect(t, ec_ok && empty_comment == "")
	hash_start, hs_ok := get(&doc, "HASH_START")
	testing.expect(t, hs_ok && hash_start == "#value")
	testing.expect(t, !has(&doc, "comment"))
	testing.expect_value(t, get_or(&doc, "MISSING_KEY", "fallback"), "fallback")
}

@(test)
test_dotenv_multiline_values :: proc(t: ^testing.T) {
	src := "ML_SINGLE='line1\r\nline2'\nML_DOUBLE=\"a\nb\"\nML_BACK=`x\r\ny`\n"
	doc, err := parse_string(src)
	defer document_destroy(&doc)
	expect_parse_error(t, err, .None, 0, 0)
	value, _ := get(&doc, "ML_SINGLE")
	testing.expect_value(t, value, "line1\nline2")
	value, _ = get(&doc, "ML_DOUBLE")
	testing.expect_value(t, value, "a\nb")
	value, _ = get(&doc, "ML_BACK")
	testing.expect_value(t, value, "x\ny")
}

@(test)
test_dotenv_expansion_forms :: proc(t: ^testing.T) {
	src := "A=alpha\n" +
		"EMPTY=\n" +
		"A_suffix=ok\n" +
		"B=$A-beta\n" +
		"VAR_UNDERSCORE=$A_suffix\n" +
		"def_colon=${UNSET:-fallback}\n" +
		"def_empty_colon=${EMPTY:-fallback}\n" +
		"def_empty_nocolon=${EMPTY-fallback}\n" +
		"def_set=${A:-fallback}\n" +
		"alt_colon=${A:+chosen}\n" +
		"alt_empty_colon=${EMPTY:+chosen}\n" +
		"alt_nocolon=${EMPTY+chosen}\n" +
		"alt_unset=${UNSET+chosen}\n" +
		"nested=${UNSET:-${A}}\n" +
		"req_ok=${A?msg}\n" +
		"req_empty=${EMPTY?msg}\n" +
		"dollar_literal=price $ end\n" +
		"cmd=$(echo hi)\n" +
		"digit=$1\n" +
		"escaped=\"\\$A\"\n"
	doc, err := parse_string(src)
	defer document_destroy(&doc)
	expect_parse_error(t, err, .None, 0, 0)
	expect_doc_value(t, &doc, "B", "alpha-beta")
	expect_doc_value(t, &doc, "VAR_UNDERSCORE", "ok")
	expect_doc_value(t, &doc, "def_colon", "fallback")
	expect_doc_value(t, &doc, "def_empty_colon", "fallback")
	expect_doc_value(t, &doc, "def_empty_nocolon", "")
	expect_doc_value(t, &doc, "def_set", "alpha")
	expect_doc_value(t, &doc, "alt_colon", "chosen")
	expect_doc_value(t, &doc, "alt_empty_colon", "")
	expect_doc_value(t, &doc, "alt_nocolon", "chosen")
	expect_doc_value(t, &doc, "alt_unset", "")
	expect_doc_value(t, &doc, "nested", "alpha")
	expect_doc_value(t, &doc, "req_ok", "alpha")
	expect_doc_value(t, &doc, "req_empty", "")
	expect_doc_value(t, &doc, "dollar_literal", "price $ end")
	expect_doc_value(t, &doc, "cmd", "$(echo hi)")
	expect_doc_value(t, &doc, "digit", "$1")
	expect_doc_value(t, &doc, "escaped", "$A")
}

@(test)
test_dotenv_expansion_fallback_and_self :: proc(t: ^testing.T) {
	values := make([dynamic]Entry, 0, 4, context.allocator)
	defer delete(values)
	append(&values, Entry{key = "EXT", value = "from-fallback"})
	append(&values, Entry{key = "SELF", value = "base"})
	doc, err := parse_string("X=$EXT\nSELF=$SELF-tailed\nY=${EXT:+yes}\nZ=${MISSING:-dflt}", DEFAULT_OPTIONS, lookup_from_array, &values)
	defer document_destroy(&doc)
	expect_parse_error(t, err, .None, 0, 0)
	expect_doc_value(t, &doc, "X", "from-fallback")
	expect_doc_value(t, &doc, "SELF", "base-tailed")
	expect_doc_value(t, &doc, "Y", "yes")
	expect_doc_value(t, &doc, "Z", "dflt")

	no_expand := DEFAULT_OPTIONS
	no_expand.expand = false
	doc2, err2 := parse_string("X=$A\nY=${A:-z}\nZ=\"\\$A\"", no_expand)
	defer document_destroy(&doc2)
	expect_parse_error(t, err2, .None, 0, 0)
	expect_doc_value(t, &doc2, "X", "$A")
	expect_doc_value(t, &doc2, "Y", "${A:-z}")
	expect_doc_value(t, &doc2, "Z", "$A")
}

@(test)
test_dotenv_cycle_depth_and_expansion_errors :: proc(t: ^testing.T) {
	doc, err := parse_string("A=$B\nB=$A\n")
	defer document_destroy(&doc)
	expect_parse_error(t, err, .Expansion_Cycle, 2, 3)
	testing.expect_value(t, err.key, "A")

	doc2, err2 := parse_string("SELF=$SELF\n")
	defer document_destroy(&doc2)
	expect_parse_error(t, err2, .Expansion_Cycle, 1, 6)
	testing.expect_value(t, err2.key, "SELF")

	doc3, err3 := parse_string("X=$NOPE\n")
	defer document_destroy(&doc3)
	expect_parse_error(t, err3, .Missing_Variable, 1, 3)
	testing.expect_value(t, err3.key, "NOPE")

	doc4, err4 := parse_string("X=${NOPE:?must be set}\n")
	defer document_destroy(&doc4)
	expect_parse_error(t, err4, .Missing_Variable, 1, 3)
	testing.expect_value(t, err4.key, "NOPE")

	doc5, err5 := parse_string("X=${NOPE}\n")
	defer document_destroy(&doc5)
	expect_parse_error(t, err5, .Missing_Variable, 1, 3)

	doc6, err6 := parse_string("X=${A\n")
	defer document_destroy(&doc6)
	expect_parse_error(t, err6, .Unterminated_Expansion, 1, 3)

	doc7, err7 := parse_string("X=${}\n")
	defer document_destroy(&doc7)
	expect_parse_error(t, err7, .Invalid_Expansion, 1, 5)

	doc8, err8 := parse_string("X=${A:2}\n")
	defer document_destroy(&doc8)
	expect_parse_error(t, err8, .Invalid_Expansion, 1, 7)

	depth_opts := DEFAULT_OPTIONS
	depth_opts.max_expand_depth = 2
	doc9, err9 := parse_string("A=$B\nB=$C\nC=$D\nD=x\n", depth_opts)
	defer document_destroy(&doc9)
	expect_parse_error(t, err9, .Expansion_Depth, 3, 3)

	nested_opts := DEFAULT_OPTIONS
	nested_opts.max_expand_depth = 1
	doc10, err10 := parse_string("A=${U:-${V:-x}}\n", nested_opts)
	defer document_destroy(&doc10)
	expect_parse_error(t, err10, .Expansion_Depth, 1, 8)
}

@(test)
test_dotenv_escape_and_syntax_errors :: proc(t: ^testing.T) {
	doc, err := parse_string("X=\"\\q\"\n")
	defer document_destroy(&doc)
	expect_parse_error(t, err, .Invalid_Escape, 1, 4)

	doc2, err2 := parse_string("X=\"\\u12G4\"\n")
	defer document_destroy(&doc2)
	expect_parse_error(t, err2, .Invalid_Unicode_Escape, 1, 4)

	doc3, err3 := parse_string("X=\"\\u12\"\n")
	defer document_destroy(&doc3)
	expect_parse_error(t, err3, .Invalid_Unicode_Escape, 1, 4)

	doc4, err4 := parse_string("X=\"\\uD800\"\n")
	defer document_destroy(&doc4)
	expect_parse_error(t, err4, .Invalid_Unicode_Escape, 1, 4)

	doc5, err5 := parse_string("X=\"\\uD83D\\uDE00\"\n")
	defer document_destroy(&doc5)
	expect_parse_error(t, err5, .None, 0, 0)
	expect_doc_value(t, &doc5, "X", "\xF0\x9F\x98\x80")

	doc6, err6 := parse_string("X=\"abc\n")
	defer document_destroy(&doc6)
	expect_parse_error(t, err6, .Unterminated_Quote, 1, 3)

	doc7, err7 := parse_string("X=\"x\" y\n")
	defer document_destroy(&doc7)
	expect_parse_error(t, err7, .Invalid_Value, 1, 7)

	doc8, err8 := parse_string("1A=x\n")
	defer document_destroy(&doc8)
	expect_parse_error(t, err8, .Invalid_Key, 1, 1)

	doc9, err9 := parse_string("A-B=x\n")
	defer document_destroy(&doc9)
	expect_parse_error(t, err9, .Invalid_Key, 1, 2)

	doc10, err10 := parse_string("A\n")
	defer document_destroy(&doc10)
	expect_parse_error(t, err10, .Missing_Equals, 1, 2)

	no_export := DEFAULT_OPTIONS
	no_export.allow_export = false
	doc11, err11 := parse_string("export A=1\n", no_export)
	defer document_destroy(&doc11)
	expect_parse_error(t, err11, .Export_Not_Allowed, 1, 1)

	small := DEFAULT_OPTIONS
	small.max_bytes = 4
	doc12, err12 := parse_string("ABCDE", small)
	defer document_destroy(&doc12)
	expect_parse_error(t, err12, .Too_Large, 1, 1)

	few := DEFAULT_OPTIONS
	few.max_entries = 2
	doc13, err13 := parse_string("A=1\nB=2\nC=3\n", few)
	defer document_destroy(&doc13)
	expect_parse_error(t, err13, .Too_Many_Entries, 3, 1)

	dups := DEFAULT_OPTIONS
	dups.reject_duplicates = true
	doc14, err14 := parse_string("A=1\nA=2\n", dups)
	defer document_destroy(&doc14)
	expect_parse_error(t, err14, .Duplicate_Key, 2, 1)

	doc15, err15 := parse_string("A=1\nB=$A\nA=2\n")
	defer document_destroy(&doc15)
	expect_parse_error(t, err15, .None, 0, 0)
	expect_doc_value(t, &doc15, "A", "2")
	expect_doc_value(t, &doc15, "B", "1")
	testing.expect_value(t, len(entries(&doc15)), 2)
}

@(test)
test_dotenv_parse_into_layering :: proc(t: ^testing.T) {
	doc, err := parse_string("A=1\nB=2\n")
	defer document_destroy(&doc)
	expect_parse_error(t, err, .None, 0, 0)
	err = parse_into(&doc, "B=3\nC=$B\nD=$A\n")
	expect_parse_error(t, err, .None, 0, 0)
	expect_doc_value(t, &doc, "A", "1")
	expect_doc_value(t, &doc, "B", "3")
	expect_doc_value(t, &doc, "C", "3")
	expect_doc_value(t, &doc, "D", "1")
	testing.expect_value(t, len(entries(&doc)), 4)

	err = parse_into(&doc, "E=4\nF=$NOPE\n")
	testing.expect_value(t, err.kind, Error_Kind.Missing_Variable)
	testing.expect(t, !has(&doc, "E"))
	testing.expect_value(t, len(entries(&doc)), 4)
}

@(test)
test_dotenv_typed_getters :: proc(t: ^testing.T) {
	src := "I=42\nNEG=-7\nBIG=18446744073709551615\nF=3.5\n" +
		"T1=YES\nT2=on\nT3=1\nT4=True\n" +
		"F1=no\nF2=OFF\nF3=0\nF4=false\nBAD=abc\nEMPTY=\n"
	doc, err := parse_string(src)
	defer document_destroy(&doc)
	expect_parse_error(t, err, .None, 0, 0)
	iv, iverr := get_int(&doc, "I")
	testing.expect(t, iverr == .None && iv == 42)
	iv, iverr = get_int(&doc, "NEG")
	testing.expect(t, iverr == .None && iv == -7)
	_, iverr = get_int(&doc, "BAD")
	testing.expect_value(t, iverr, Value_Error.Invalid)
	_, iverr = get_int(&doc, "EMPTY")
	testing.expect_value(t, iverr, Value_Error.Invalid)
	_, iverr = get_int(&doc, "MISSING")
	testing.expect_value(t, iverr, Value_Error.Missing)
	uv, uerr := get_u64(&doc, "BIG")
	testing.expect(t, uerr == .None && uv == max(u64))
	_, uerr = get_u64(&doc, "NEG")
	testing.expect_value(t, uerr, Value_Error.Invalid)
	fv, ferr := get_f64(&doc, "F")
	testing.expect(t, ferr == .None && fv == 3.5)
	bv, berr := get_bool(&doc, "T1")
	testing.expect(t, berr == .None && bv)
	bv, berr = get_bool(&doc, "T2")
	testing.expect(t, berr == .None && bv)
	bv, berr = get_bool(&doc, "T3")
	testing.expect(t, berr == .None && bv)
	bv, berr = get_bool(&doc, "T4")
	testing.expect(t, berr == .None && bv)
	bv, berr = get_bool(&doc, "F1")
	testing.expect(t, berr == .None && !bv)
	bv, berr = get_bool(&doc, "F2")
	testing.expect(t, berr == .None && !bv)
	bv, berr = get_bool(&doc, "F3")
	testing.expect(t, berr == .None && !bv)
	bv, berr = get_bool(&doc, "F4")
	testing.expect(t, berr == .None && !bv)
	_, berr = get_bool(&doc, "BAD")
	testing.expect_value(t, berr, Value_Error.Invalid)
	_, berr = get_bool(&doc, "MISSING")
	testing.expect_value(t, berr, Value_Error.Missing)
}

@(test)
test_dotenv_encode_round_trip :: proc(t: ^testing.T) {
	src := "PLAIN=value\n" +
		"EMPTY=\n" +
		"SPACES=hello world\n" +
		"HASH=https://x#y\n" +
		"DOLLAR=\"\\$HOME\"\n" +
		"NEWLINE=\"a\\nb\\tc\"\n" +
		"QUOTE=\"\\\"q\\\"\"\n" +
		"UNI=caf\\u00e9\n"
	doc, err := parse_string(src)
	defer document_destroy(&doc)
	expect_parse_error(t, err, .None, 0, 0)
	encoded, eerr := encode(&doc)
	defer delete(encoded)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	testing.expect(t, strings.has_prefix(encoded, "PLAIN=value\nEMPTY=\n"))
	testing.expect(t, strings.contains(encoded, `DOLLAR="\$HOME"`))
	testing.expect(t, strings.contains(encoded, `NEWLINE="a\nb\tc"`))

	doc2, err2 := parse_string(encoded)
	defer document_destroy(&doc2)
	expect_parse_error(t, err2, .None, 0, 0)
	testing.expect_value(t, len(entries(&doc2)), len(entries(&doc)))
	for entry, idx in entries(&doc) {
		got, ok := get(&doc2, entry.key)
		testing.expect(t, ok)
		testing.expectf(t, got == entry.value, "%s: got %q, want %q", entry.key, got, entry.value)
		testing.expect_value(t, entries(&doc2)[idx].key, entry.key)
	}

	empty_doc: Document
	empty_out, empty_err := encode(&empty_doc)
	testing.expect(t, empty_err == .None && empty_out == "")
	empty_out2, empty_err2 := encode(nil)
	testing.expect(t, empty_err2 == .None && empty_out2 == "")
}

@(test)
test_dotenv_tracking_allocator_no_leaks :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	src := "A=alpha\nB=$A-beta\nC=\"line1\\n${A}\"\nD='multi\nline'\nexport E=ok # comment\n"
	doc, err := parse_string(src, DEFAULT_OPTIONS, nil, nil, alloc)
	testing.expect_value(t, err.kind, Error_Kind.None)
	err = parse_into(&doc, "F=${UNSET:-${A}}\n")
	testing.expect_value(t, err.kind, Error_Kind.None)
	out, eerr := encode(&doc, alloc)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	delete(out, alloc)
	document_destroy(&doc)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)

	bad_doc, bad_err := parse_string("X=$MISSING_KEY\n", DEFAULT_OPTIONS, nil, nil, alloc)
	testing.expect_value(t, bad_err.kind, Error_Kind.Missing_Variable)
	testing.expect_value(t, bad_err.key, "MISSING_KEY")
	document_destroy(&bad_doc)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_dotenv_os_parse_file_and_parse_files :: proc(t: ^testing.T) {
	tmp_dir, terr := os.temp_dir(context.allocator)
	testing.expect(t, terr == nil)
	defer delete(tmp_dir, context.allocator)
	pid := os.get_pid()
	base, _ := os.join_path({tmp_dir, fmt.tprintf("onaz_dotenv_%d_base.env", pid)}, context.temp_allocator)
	over, _ := os.join_path({tmp_dir, fmt.tprintf("onaz_dotenv_%d_over.env", pid)}, context.temp_allocator)
	env_path, _ := os.join_path({tmp_dir, fmt.tprintf("onaz_dotenv_%d_env.env", pid)}, context.temp_allocator)
	missing, _ := os.join_path({tmp_dir, fmt.tprintf("onaz_dotenv_%d_missing.env", pid)}, context.temp_allocator)
	_ = os.remove(base)
	_ = os.remove(over)
	_ = os.remove(env_path)
	_ = os.remove(missing)
	defer {
		_ = os.remove(base)
		_ = os.remove(over)
		_ = os.remove(env_path)
	}
	testing.expect(t, os.write_entire_file(base, "A=1\nB=2\n") == nil)
	testing.expect(t, os.write_entire_file(over, "B=3\nC=$B\n") == nil)

	doc, err := parse_file(base, DEFAULT_OPTIONS, false)
	defer document_destroy(&doc)
	expect_parse_error(t, err, .None, 0, 0)
	expect_doc_value(t, &doc, "A", "1")
	expect_doc_value(t, &doc, "B", "2")

	layered, lerr := parse_files([]string{base, over}, DEFAULT_OPTIONS, false, false)
	defer document_destroy(&layered)
	expect_parse_error(t, lerr, .None, 0, 0)
	expect_doc_value(t, &layered, "A", "1")
	expect_doc_value(t, &layered, "B", "3")
	expect_doc_value(t, &layered, "C", "3")

	ignored, ierr := parse_files([]string{base, missing, over}, DEFAULT_OPTIONS, true, false)
	defer document_destroy(&ignored)
	expect_parse_error(t, ierr, .None, 0, 0)
	expect_doc_value(t, &ignored, "B", "3")

	failed, ferr := parse_files([]string{base, missing}, DEFAULT_OPTIONS, false, false)
	defer document_destroy(&failed)
	expect_parse_error(t, ferr, .Io_Error, 1, 1)
	expect_doc_value(t, &failed, "A", "1")

	none_doc, nerr := parse_file(missing, DEFAULT_OPTIONS, false)
	defer document_destroy(&none_doc)
	expect_parse_error(t, nerr, .Io_Error, 1, 1)

	env_key := "ONAZ_DOTENV_TEST_ENV_PROC"
	_ = os.unset_env(env_key)
	testing.expect(t, os.set_env(env_key, "from-env") == nil)
	defer _ = os.unset_env(env_key)
	env_src := strings.concatenate({"P=$", env_key, "\nQ=${ONAZ_DOTENV_TEST_UNSET_VAR:-dflt}\n"}, context.temp_allocator)
	testing.expect(t, os.write_entire_file(env_path, env_src) == nil)
	env_doc, eerr := parse_file(env_path, DEFAULT_OPTIONS, true)
	defer document_destroy(&env_doc)
	expect_parse_error(t, eerr, .None, 0, 0)
	expect_doc_value(t, &env_doc, "P", "from-env")
	expect_doc_value(t, &env_doc, "Q", "dflt")
}

@(test)
test_dotenv_apply_to_env_and_load_file :: proc(t: ^testing.T) {
	existing_key := "ONAZ_DOTENV_TEST_EXISTING"
	new_key := "ONAZ_DOTENV_TEST_NEW"
	_ = os.unset_env(existing_key)
	_ = os.unset_env(new_key)
	defer _ = os.unset_env(existing_key)
	defer _ = os.unset_env(new_key)
	testing.expect(t, os.set_env(existing_key, "keep") == nil)

	doc, err := parse_string(fmt.tprintf("%s=new\n%s=added\n", existing_key, new_key))
	defer document_destroy(&doc)
	expect_parse_error(t, err, .None, 0, 0)
	applied, aerr := apply_to_env(&doc, false)
	testing.expect(t, aerr == nil)
	testing.expect_value(t, applied, 1)
	value, found := os.lookup_env(existing_key, context.allocator)
	testing.expect(t, found)
	testing.expect_value(t, value, "keep")
	if found {
		delete(value, context.allocator)
	}
	value, found = os.lookup_env(new_key, context.allocator)
	testing.expect(t, found)
	testing.expect_value(t, value, "added")
	if found {
		delete(value, context.allocator)
	}
	applied, aerr = apply_to_env(&doc, true)
	testing.expect(t, aerr == nil)
	testing.expect_value(t, applied, 2)
	value, found = os.lookup_env(existing_key, context.allocator)
	testing.expect(t, found)
	testing.expect_value(t, value, "new")
	if found {
		delete(value, context.allocator)
	}
	applied, aerr = apply_to_env(nil, false)
	testing.expect(t, aerr == nil && applied == 0)

	load_a := "ONAZ_DOTENV_TEST_LOAD_A"
	load_b := "ONAZ_DOTENV_TEST_LOAD_B"
	_ = os.unset_env(load_a)
	_ = os.unset_env(load_b)
	defer _ = os.unset_env(load_a)
	defer _ = os.unset_env(load_b)
	tmp_dir, terr := os.temp_dir(context.allocator)
	testing.expect(t, terr == nil)
	defer delete(tmp_dir, context.allocator)
	pid := os.get_pid()
	path, _ := os.join_path({tmp_dir, fmt.tprintf("onaz_dotenv_%d_load.env", pid)}, context.temp_allocator)
	bad_path, _ := os.join_path({tmp_dir, fmt.tprintf("onaz_dotenv_%d_bad.env", pid)}, context.temp_allocator)
	override_path, _ := os.join_path({tmp_dir, fmt.tprintf("onaz_dotenv_%d_override.env", pid)}, context.temp_allocator)
	missing_path, _ := os.join_path({tmp_dir, fmt.tprintf("onaz_dotenv_%d_no_such.env", pid)}, context.temp_allocator)
	_ = os.remove(path)
	_ = os.remove(bad_path)
	_ = os.remove(override_path)
	_ = os.remove(missing_path)
	defer {
		_ = os.remove(path)
		_ = os.remove(bad_path)
		_ = os.remove(override_path)
	}
	testing.expect(t, os.write_entire_file(path,
		fmt.tprintf("%s=one\n%s=$%s\n", load_a, load_b, load_a)) == nil)
	loaded, lerr := load_file(path)
	testing.expect_value(t, lerr, Load_Error.None)
	testing.expect_value(t, loaded, 2)
	value, found = os.lookup_env(load_b, context.allocator)
	testing.expect(t, found)
	testing.expect_value(t, value, "one")
	if found {
		delete(value, context.allocator)
	}
	loaded, lerr = load_file(missing_path)
	testing.expect_value(t, lerr, Load_Error.Io_Error)
	testing.expect_value(t, loaded, 0)

	testing.expect(t, os.write_entire_file(bad_path, "X=$NOPE\n") == nil)
	loaded, lerr = load_file(bad_path)
	testing.expect_value(t, lerr, Load_Error.Syntax_Error)
	testing.expect_value(t, loaded, 0)

	testing.expect(t, os.write_entire_file(override_path, fmt.tprintf("%s=two\n", load_a)) == nil)
	testing.expect(t, os.set_env(load_a, "old") == nil)
	loaded, lerr = load_file(override_path)
	testing.expect_value(t, lerr, Load_Error.None)
	testing.expect_value(t, loaded, 0)
	loaded, lerr = load_file(override_path, DEFAULT_OPTIONS, true)
	testing.expect_value(t, lerr, Load_Error.None)
	testing.expect_value(t, loaded, 1)
	value, found = os.lookup_env(load_a, context.allocator)
	testing.expect(t, found)
	testing.expect_value(t, value, "two")
	if found {
		delete(value, context.allocator)
	}

	zero_opt_doc, zerr := parse_string("RAW=$NO_EXPAND\n", Options{expand = false})
	defer document_destroy(&zero_opt_doc)
	expect_parse_error(t, zerr, .None, 0, 0)
	expect_doc_value(t, &zero_opt_doc, "RAW", "$NO_EXPAND")
}
