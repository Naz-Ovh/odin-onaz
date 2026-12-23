package main

import "core:fmt"
import "core:os"
import "core:strconv"

USAGE :: "usage: secp_compare <diff|bench|size|vectors> [options]\n"

main :: proc() {
	os.exit(run_cli(os.args[1:]))
}

@(private)
usage_error :: proc(message: string) -> int {
	if len(message) > 0 {
		fmt.eprintfln("secp_compare: %s", message)
	}
	fmt.eprint(USAGE)
	return 2
}

@(private)
run_diff_cli :: proc(args: []string) -> int {
	count := DEFAULT_COUNT
	seed := DEFAULT_SEED
	self_test := false
	i := 0
	for i < len(args) {
		arg := args[i]
		switch arg {
		case "--count":
			if i + 1 >= len(args) {
				return usage_error("--count requires a value")
			}
			value, ok := strconv.parse_u64(args[i + 1])
			if !ok || value > u64(max(int)) {
				return usage_error("invalid --count value")
			}
			count = int(value)
			i += 2
		case "--seed":
			if i + 1 >= len(args) {
				return usage_error("--seed requires a value")
			}
			value, ok := strconv.parse_u64(args[i + 1])
			if !ok {
				return usage_error("invalid --seed value")
			}
			seed = value
			i += 2
		case "--self-test":
			self_test = true
			i += 1
		case:
			return usage_error(fmt.tprintf("unknown option %s", arg))
		}
	}
	return run_diff_command(seed, count, self_test)
}

run_cli :: proc(args: []string) -> int {
	if len(args) == 0 {
		return usage_error("missing command")
	}
	command := args[0]
	rest := args[1:]
	switch command {
	case "diff":
		return run_diff_cli(rest)
	case "bench":
		if len(rest) != 0 {
			return usage_error("bench takes no options")
		}
		return run_bench()
	case "size":
		if len(rest) != 0 {
			return usage_error("size takes no options")
		}
		return run_size()
	case "vectors":
		if len(rest) != 0 {
			return usage_error("vectors takes no options")
		}
		return run_vectors()
	case:
		return usage_error(fmt.tprintf("unknown command %s", command))
	}
	return 2
}
