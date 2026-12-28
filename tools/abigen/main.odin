package main

import "core:fmt"
import "core:os"
import "core:strings"
import onaz_version "onaz:version"

USAGE :: `usage: odin run tools/abigen -collection:onaz=lib -- <in.abi.json> <out.odin> -package:<name> [-prefix:<Name>]
       odin run tools/abigen -collection:onaz=lib -- (--version|version)`

@(private)
usage_error :: proc(message: string) {
	fmt.eprintf("abigen: %s\n%s\n", message, USAGE)
}

// version_args reports whether args is exactly the version command, ignoring "--" separators.
@(private)
version_args :: proc(args: []string) -> bool {
	count := 0
	is_version := false
	for arg in args {
		if arg == "--" {
			continue
		}
		count += 1
		is_version = arg == "version" || arg == "--version"
	}
	return count == 1 && is_version
}

@(private)
run_cli :: proc(args: []string) -> bool {
	if version_args(args) {
		fmt.println("abigen", onaz_version.current())
		return true
	}
	input_path := ""
	output_path := ""
	package_name := ""
	prefix := ""
	positionals := 0
	for arg in args {
		if arg == "--" {
			continue
		}
		if strings.has_prefix(arg, "-package:") {
			package_name = arg[len("-package:"):]
		} else if strings.has_prefix(arg, "-prefix:") {
			prefix = arg[len("-prefix:"):]
		} else if strings.has_prefix(arg, "-") {
			usage_error("unknown option")
			return false
		} else if positionals == 0 {
			input_path = arg
			positionals += 1
		} else if positionals == 1 {
			output_path = arg
			positionals += 1
		} else {
			usage_error("too many positional arguments")
			return false
		}
	}
	if positionals != 2 || len(package_name) == 0 {
		usage_error("missing input, output or -package")
		return false
	}
	if !valid_identifier(package_name) {
		usage_error("invalid package name")
		return false
	}
	if len(prefix) > 0 && !valid_identifier(prefix) {
		usage_error("invalid prefix")
		return false
	}
	raw, rerr := os.read_entire_file(input_path, context.allocator)
	if rerr != nil {
		fmt.eprintf("abigen: cannot read %s: %v\n", input_path, rerr)
		return false
	}
	defer delete(raw)
	generated, gerr := generate_odin(raw, package_name, prefix, context.allocator)
	if gerr != .None {
		fmt.eprintf("abigen: cannot parse %s: %v\n", input_path, gerr)
		return false
	}
	defer delete(generated)
	werr := os.write_entire_file(output_path, generated)
	if werr != nil {
		fmt.eprintf("abigen: cannot write %s: %v\n", output_path, werr)
		return false
	}
	return true
}

main :: proc() {
	args := os.args[1:]
	if !run_cli(args) {
		os.exit(1)
	}
}
