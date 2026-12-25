// Command-line options and substring filter helper.
package main

import "core:fmt"
import "core:strconv"
import "core:strings"

DEFAULT_ROUNDS :: 5
MAX_ROUNDS :: 1000

USAGE :: "usage: bench_ui [-filter:<text>] [-frames:<n>] [-out:<file>] [-against:<file>] [-versus:<binary>] [-rounds:<n>]"

Options :: struct {
	filter:       string,
	frames:       int, // 0 = per-case default; > 0 overrides all cases
	out_path:     string,
	against_path: string,
	versus_path:  string,
	rounds:       int,
	show_help:    bool,
}

@(require_results)
parse_options :: proc(args: []string) -> (Options, bool) {
	opts := Options{rounds = DEFAULT_ROUNDS}
	for arg in args {
		if strings.has_prefix(arg, "-filter:") {
			opts.filter = arg[len("-filter:"):]
		} else if strings.has_prefix(arg, "-out:") {
			opts.out_path = arg[len("-out:"):]
			if len(opts.out_path) == 0 {
				fmt.eprintln("bench_ui: -out needs a path")
				return opts, false
			}
		} else if strings.has_prefix(arg, "-against:") {
			opts.against_path = arg[len("-against:"):]
			if len(opts.against_path) == 0 {
				fmt.eprintln("bench_ui: -against needs a path")
				return opts, false
			}
		} else if strings.has_prefix(arg, "-versus:") {
			opts.versus_path = arg[len("-versus:"):]
			if len(opts.versus_path) == 0 {
				fmt.eprintln("bench_ui: -versus needs a binary path")
				return opts, false
			}
		} else if strings.has_prefix(arg, "-rounds:") {
			v := arg[len("-rounds:"):]
			n, ok := strconv.parse_int(v)
			if !ok || n <= 0 || n > MAX_ROUNDS {
				fmt.eprintfln("bench_ui: -rounds needs an integer in 1..%d, got %q", MAX_ROUNDS, v)
				return opts, false
			}
			opts.rounds = n
		} else if strings.has_prefix(arg, "-frames:") {
			v := arg[len("-frames:"):]
			n, ok := strconv.parse_int(v)
			if !ok || n <= 0 || n > MAX_FRAMES {
				fmt.eprintfln("bench_ui: -frames needs an integer in 1..%d, got %q", MAX_FRAMES, v)
				return opts, false
			}
			opts.frames = n
		} else if arg == "-h" || arg == "--help" || arg == "help" {
			opts.show_help = true
		} else {
			fmt.eprintfln("bench_ui: unknown option %s", arg)
			return opts, false
		}
	}
	return opts, true
}

@(require_results)
contains_text :: proc(haystack, needle: string) -> bool {
	return needle == "" || strings.contains(haystack, needle)
}
