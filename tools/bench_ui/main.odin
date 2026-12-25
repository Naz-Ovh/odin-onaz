// onaz:ui benchmark: build, scenes, fill, input and memory cases.
package main

import "core:fmt"
import "core:os"

main :: proc() {
	code := run(os.args[1:])
	if code != 0 {
		os.exit(code)
	}
}

// run parses options and dispatches normal, against or versus execution.
@(require_results)
run :: proc(args: []string) -> int {
	opts, parsed := parse_options(args)
	if !parsed {
		return 2
	}
	if opts.show_help {
		fmt.println(USAGE)
		return 0
	}
	if opts.against_path != "" && opts.versus_path != "" {
		fmt.eprintln("bench_ui: choose one of -against and -versus")
		return 2
	}
	if opts.versus_path != "" {
		if !run_versus(opts) {
			return 1
		}
		return 0
	}

	env: Bench_Env
	if !bench_env_init(&env, opts.filter) {
		return 1
	}
	defer bench_env_destroy(&env)

	results: [dynamic]Result
	defer delete(results)
	if !execute_cases(&env, opts, &results) {
		return 1
	}
	ordered := reorder_results(results[:])
	defer delete(ordered)
	if !output_results(opts, ordered[:]) {
		return 1
	}
	return 0
}
