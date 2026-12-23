package main

import "core:fmt"
import "core:os"
import "core:strings"

Opt :: enum {
	Speed,
	Size,
}

opt_flag :: proc(opt: Opt) -> string {
	switch opt {
	case .Speed:
		return "-o:speed"
	case .Size:
		return "-o:size"
	}
	return "-o:speed"
}

opt_name :: proc(opt: Opt) -> string {
	switch opt {
	case .Speed:
		return "speed"
	case .Size:
		return "size"
	}
	return "speed"
}

usage :: proc() {
	fmt.eprintln("usage: nsecp256k1_ct <asm|timing|all> [--opt speed|size]")
}

run_command :: proc(cmd: []string) -> (stdout: []byte, ok: bool) {
	state, out, errout, err := os.process_exec(os.Process_Desc{command = cmd}, context.allocator)
	if err != nil {
		fmt.eprintfln("nsecp256k1_ct: cannot run %s: %v", cmd[0], err)
		if out != nil {
			delete(out)
		}
		if errout != nil {
			delete(errout)
		}
		return nil, false
	}
	if !state.exited || !state.success || state.exit_code != 0 {
		fmt.eprintfln("nsecp256k1_ct: command failed (exit %d): %s", state.exit_code, cmd[0])
		if len(errout) > 0 {
			fmt.eprintln(strings.trim_space(string(errout)))
		}
		if out != nil {
			delete(out)
		}
		if errout != nil {
			delete(errout)
		}
		return nil, false
	}
	if errout != nil {
		delete(errout)
	}
	return out, true
}

make_work_dir :: proc() -> (string, bool) {
	dir, err := os.make_directory_temp("", "nsecp256k1-ct-*", context.allocator)
	if err != nil {
		fmt.eprintfln("nsecp256k1_ct: cannot create temp directory: %v", err)
		return "", false
	}
	return dir, true
}

main :: proc() {
	args := os.args
	if len(args) >= 2 && args[1] == "__bench" {
		if len(args) != 3 {
			os.exit(2)
		}
		run_bench_child(args[2])
		return
	}

	mode := ""
	opt := Opt.Speed
	i := 1
	for i < len(args) {
		arg := args[i]
		if arg == "--opt" {
			if i + 1 >= len(args) {
				usage()
				os.exit(2)
			}
			i += 1
			switch args[i] {
			case "speed":
				opt = .Speed
			case "size":
				opt = .Size
			case:
				usage()
				os.exit(2)
			}
		} else if strings.has_prefix(arg, "--opt=") {
			value := arg[len("--opt="):]
			switch value {
			case "speed":
				opt = .Speed
			case "size":
				opt = .Size
			case:
				usage()
				os.exit(2)
			}
		} else if mode == "" && (arg == "asm" || arg == "timing" || arg == "all") {
			mode = arg
		} else {
			usage()
			os.exit(2)
		}
		i += 1
	}
	if mode == "" {
		usage()
		os.exit(2)
	}

	exit_code := 0
	if mode == "asm" || mode == "all" {
		if run_asm_check(opt) != 0 {
			exit_code = 1
		}
	}
	if mode == "timing" || mode == "all" {
		if run_timing_check(opt) != 0 {
			exit_code = 1
		}
	}
	os.exit(exit_code)
}
