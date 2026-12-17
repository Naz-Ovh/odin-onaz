#+build !freestanding
#+build !js
package clio

import "core:mem"
import "core:testing"

@(test)
test_bind_args_and_errors :: proc(t: ^testing.T) {
	pairs := [?]Test_Env_Pair{{"CLIO_BIND_TOKEN", "envtok"}}
	pairs_slice := pairs[:]
	args := []string{"--port", "9090", "-v", "-o", "out.bin", "--ratio", "2.25", "--limit", "42", "--mode", "Slow", "-N", "-N", "input.txt"}
	cfg: Bind_Config
	cfg.ignored = "keep"
	err := bind_args(args, &cfg, test_env_lookup, rawptr(&pairs_slice))
	expect_kind(t, err, .None)
	testing.expect(t, cfg.port == 9090 && cfg.token == "envtok" && cfg.verbose && cfg.color)
	testing.expect(t, cfg.name == "anonymous" && cfg.ratio == 2.25 && cfg.limit == 42)
	testing.expect(t, cfg.mode == Bind_Mode.Slow && cfg.output == "out.bin" && cfg.count == 2)
	testing.expect(t, cfg.input == "input.txt" && cfg.ignored == "keep")
	cfg2: Bind_Config
	neg_args := []string{"--token", "cli", "--no-color", "--port", "-5", "in"}
	err = bind_args(neg_args, &cfg2, test_env_lookup, rawptr(&pairs_slice))
	expect_kind(t, err, .None)
	testing.expect(t, cfg2.token == "cli" && !cfg2.color && cfg2.port == -5)
	cfg3: Bind_Config
	missing_token := bind_args([]string{"in"}, &cfg3)
	expect_kind(t, missing_token, .Missing_Required)
	testing.expect_value(t, missing_token.name, "token")
	cfg4: Bind_Config
	enum_err := bind_args([]string{"--token", "x", "--mode", "Fas", "in"}, &cfg4, test_env_lookup, rawptr(&pairs_slice))
	expect_kind(t, enum_err, .Invalid_Choice)
	testing.expect(t, enum_err.name == "mode" && enum_err.suggestion == "Fast")
	cfg5: Bind_Config
	overflow_err := bind_args([]string{"--token", "x", "--limit", "99999999999", "in"}, &cfg5, test_env_lookup, rawptr(&pairs_slice))
	expect_kind(t, overflow_err, .Invalid_Value)
	testing.expect_value(t, overflow_err.message, "integer out of range")
	cfg6: Bind_Config
	input_err := bind_args([]string{"--token", "x"}, &cfg6, test_env_lookup, rawptr(&pairs_slice))
	expect_kind(t, input_err, .Missing_Required)
	testing.expect_value(t, input_err.name, "input")
	bad_cfg: Bind_Unsupported
	unsupported_err := bind_args([]string{}, &bad_cfg)
	expect_kind(t, unsupported_err, .Invalid_Value)
	testing.expect_value(t, unsupported_err.name, "items")
	cfg7: Bind_Config
	unknown_err := bind_args([]string{"--token", "x", "--prot", "1", "in"}, &cfg7, test_env_lookup, rawptr(&pairs_slice))
	expect_kind(t, unknown_err, .Unknown_Flag)
	testing.expect_value(t, unknown_err.suggestion, "port")
}

@(test)
test_bind_args_zero_alloc :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	pairs := [?]Test_Env_Pair{{"CLIO_BIND_TOKEN", "envtok"}}
	pairs_slice := pairs[:]
	args := []string{"--port", "8080", "-v", "--ratio", "1.5", "-o", "out", "in"}
	cfg: Bind_Config
	err := bind_args(args, &cfg, test_env_lookup, rawptr(&pairs_slice))
	context.allocator = old
	expect_kind(t, err, .None)
	testing.expect(t, cfg.port == 8080 && cfg.verbose && cfg.token == "envtok" && cfg.input == "in")
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}


@(private)
Bind_Mode :: enum {
	Fast,
	Slow,
}

@(private)
Bind_Config :: struct {
	port:    int       `clio:"short=p,long=port,env=CLIO_BIND_PORT,default=8080,help=Listen port"`,
	token:   string    `clio:"long=token,env=CLIO_BIND_TOKEN,required"`,
	verbose: bool      `clio:"short=v,long=verbose,help=Verbose"`,
	color:   bool      `clio:"long=color,default=true"`,
	name:    string    `clio:"short=n,long=name,default=anonymous"`,
	ratio:   f64       `clio:"long=ratio,default=0.5"`,
	limit:   u32       `clio:"long=limit,default=10"`,
	mode:    Bind_Mode `clio:"long=mode,default=Fast"`,
	output:  string    `clio:"short=o,long=output"`,
	count:   int       `clio:"short=N,long=count,count"`,
	input:   string    `clio:"pos,help=Input file"`,
	ignored: string,
}

@(private)
Bind_Unsupported :: struct {
	items: []string `clio:"long=items"`,
}
