package main

import "core:fmt"
import "core:os"
import "core:strings"

Size_Mode :: enum {
	Speed,
	Size,
}

Size_Suite :: enum {
	Sign,
	Sign_Verify,
}

Size_Variant :: enum {
	None,
	C,
	Candidate,
}

@(private)
append_array_body :: proc(b: ^strings.Builder, data: []u8) {
	for value, i in data {
		if i % 12 == 0 {
			strings.write_string(b, "\n\t\t")
		}
		fmt.sbprintf(b, "0x%02x,", value)
	}
	strings.write_string(b, "\n\t")
}

@(private)
size_program_source :: proc(suite: Size_Suite, variant: Size_Variant) -> string {
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "package main\n\nimport \"core:os\"\n")
	if variant == .None {
		strings.write_string(&b, "\nmain :: proc() {\n\tos.exit(0)\n}\n")
		return strings.clone(strings.to_string(b))
	}
	path := REFERENCE_PACKAGE_PATH if variant == .C else CANDIDATE_PACKAGE_PATH
	fmt.sbprintf(&b, "import pkg \"%s\"\n", path)
	strings.write_string(&b, "\nmain :: proc() {\n")
	strings.write_string(&b, "\tctx, err := pkg.context_create(false)\n")
	strings.write_string(&b, "\tif err != .None {\n\t\tos.exit(2)\n\t}\n")
	hash: [32]u8
	for i in 0 ..< 32 {
		hash[i] = u8((i * 11 + 5) & 0xff)
	}
	strings.write_string(&b, "\thash := [32]u8{")
	append_array_body(&b, hash[:])
	strings.write_string(&b, "}\n")
	key: [32]u8
	key[31] = 1
	strings.write_string(&b, "\tkey := pkg.Secret_Key{")
	append_array_body(&b, key[:])
	strings.write_string(&b, "}\n")
	strings.write_string(&b, "\tsig, serr := pkg.sign(&ctx, hash, key)\n")
	strings.write_string(&b, "\tif serr != .None {\n\t\tpkg.context_destroy(&ctx)\n\t\tos.exit(3)\n\t}\n")
	if suite == .Sign_Verify {
		strings.write_string(&b, "\tpub := [33]u8{")
		append_array_body(&b, GENERATOR_COMPRESSED[:])
		strings.write_string(&b, "}\n")
		strings.write_string(&b, "\tok := pkg.verify(&ctx, hash, sig, pub[:])\n")
		strings.write_string(&b, "\tpkg.context_destroy(&ctx)\n")
		strings.write_string(&b, "\tif !ok {\n\t\tos.exit(4)\n\t}\n")
	} else {
		strings.write_string(&b, "\tpkg.context_destroy(&ctx)\n")
	}
	strings.write_string(&b, "\tos.exit(int(sig[0] & 1))\n}\n")
	return strings.clone(strings.to_string(b))
}

@(private)
run_simple_command :: proc(args: []string) -> bool {
	process, start_err := os.process_start({command = args, stdout = os.stdout, stderr = os.stderr})
	if start_err != nil {
		fmt.eprintfln("size: cannot start %s: %v", args[0], start_err)
		return false
	}
	state, wait_err := os.process_wait(process)
	if wait_err != nil {
		fmt.eprintfln("size: waiting for %s failed: %v", args[0], wait_err)
		return false
	}
	if !state.success {
		fmt.eprintfln("size: %s failed (exit %d)", args[0], state.exit_code)
		return false
	}
	return true
}

@(private)
file_byte_size :: proc(path: string) -> (i64, bool) {
	f, err := os.open(path)
	if err != nil {
		fmt.eprintfln("size: cannot open %s: %v", path, err)
		return 0, false
	}
	defer os.close(f)
	size, serr := os.file_size(f)
	if serr != nil {
		fmt.eprintfln("size: cannot size %s: %v", path, serr)
		return 0, false
	}
	return size, true
}

@(private)
build_size_variant :: proc(
	collection: string,
	temp_dir: string,
	name: string,
	mode: Size_Mode,
	suite: Size_Suite,
	variant: Size_Variant,
) -> (i64, bool) {
	work_dir, join_err := os.join_path({temp_dir, name}, context.allocator)
	if join_err != nil {
		fmt.eprintln("size: cannot form temp path")
		return 0, false
	}
	if mk_err := os.make_directory(work_dir); mk_err != nil {
		fmt.eprintfln("size: cannot make %s: %v", work_dir, mk_err)
		return 0, false
	}
	source := size_program_source(suite, variant)
	defer delete(source)
	src_path, src_join_err := os.join_path({work_dir, "main.odin"}, context.allocator)
	if src_join_err != nil {
		fmt.eprintln("size: cannot form source path")
		return 0, false
	}
	if werr := os.write_entire_file(src_path, source); werr != nil {
		fmt.eprintfln("size: cannot write %s: %v", src_path, werr)
		return 0, false
	}
	exe_path, exe_join_err := os.join_path({work_dir, "program"}, context.allocator)
	if exe_join_err != nil {
		fmt.eprintln("size: cannot form output path")
		return 0, false
	}
	opt := "speed" if mode == .Speed else "size"
	collection_flag := fmt.aprintf("-collection:onaz=%s", collection)
	defer delete(collection_flag)
	out_flag := fmt.aprintf("-out:%s", exe_path)
	defer delete(out_flag)
	build_args := []string{"odin", "build", work_dir, collection_flag, fmt.tprintf("-o:%s", opt), out_flag}
	if !run_simple_command(build_args) {
		return 0, false
	}
	stripped, strip_join_err := os.join_path({work_dir, "program.stripped"}, context.allocator)
	if strip_join_err != nil {
		fmt.eprintln("size: cannot form stripped path")
		return 0, false
	}
	if cerr := os.copy_file(stripped, exe_path); cerr != nil {
		fmt.eprintfln("size: cannot copy %s: %v", exe_path, cerr)
		return 0, false
	}
	if !run_simple_command({"strip", stripped}) {
		return 0, false
	}
	return file_byte_size(stripped)
}

run_size :: proc() -> int {
	cwd, cwd_err := os.get_working_directory(context.allocator)
	if cwd_err != nil {
		fmt.eprintln("size: cannot get working directory")
		return 1
	}
	collection, join_err := os.join_path({cwd, "lib"}, context.allocator)
	if join_err != nil || !os.is_directory(collection) {
		fmt.eprintln("size: lib directory not found; run from the repository root")
		return 1
	}
	temp_dir, temp_err := os.make_directory_temp("", "secp_compare_size_*", context.allocator)
	if temp_err != nil {
		fmt.eprintfln("size: cannot create temp directory: %v", temp_err)
		return 1
	}
	defer os.remove_all(temp_dir)
	for mode in ([2]Size_Mode{.Speed, .Size}) {
		for suite in ([2]Size_Suite{.Sign, .Sign_Verify}) {
			suite_name := "sign" if suite == .Sign else "sign+verify"
			mode_name := "speed" if mode == .Speed else "size"
			none_size, none_ok := build_size_variant(collection, temp_dir, fmt.tprintf("%s_%s_none", mode_name, suite_name), mode, suite, .None)
			if !none_ok {
				return 1
			}
			c_size, c_ok := build_size_variant(collection, temp_dir, fmt.tprintf("%s_%s_c", mode_name, suite_name), mode, suite, .C)
			if !c_ok {
				return 1
			}
			cand_size, cand_ok := build_size_variant(collection, temp_dir, fmt.tprintf("%s_%s_candidate", mode_name, suite_name), mode, suite, .Candidate)
			if !cand_ok {
				return 1
			}
			c_added := c_size - none_size
			cand_added := cand_size - none_size
			fmt.printfln(
				"size mode=%-5s suite=%-11s none=%d C=%d (+%d) candidate=%d (+%d) candidate-C=%+d",
				mode_name,
				suite_name,
				none_size,
				c_size,
				c_added,
				cand_size,
				cand_added,
				cand_added - c_added,
			)
		}
	}
	fmt.println("size: ok")
	return 0
}
