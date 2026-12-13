package jsdecipher

import "core:testing"
import js "onaz:js"
import youtube "onaz:download/detect/youtube"

// The same tiny fake player the youtube solver tests scan and
// patch: Url.get reverses the n parameter, the signature call
// reverses then drops the last character.
FAKE_PLAYER :: "var _yt_player={};(function(g){var window=this;\n" +
	"g.Url=function(u,b){this.q=u.split(\"n=\")[1]};\n" +
	"g.Url.prototype.get=function(k){return decodeURIComponent(this.q).split(\"\").reverse().join(\"\")};\n" +
	"var G=function(a,b,s){return s.split(\"\").reverse().join(\"\")};\n" +
	"var F=function(a,b,s){return s.slice(0,-1)};\n" +
	"var use=function(a){a=F(1,2,G(3,4,a));return a};\n" +
	"var nn=function(a){var c=(new g.Url(a,!0)).get(\"n\");return c};\n" +
	"navigator.userAgent.indexOf(\"x\");document.createElement(\"div\").style.x=1;\n" +
	"})(_yt_player);"

HOSTILE_PLAYER :: "var _yt_player={};(function(g){var window=this;\n" +
	"g.Url=function(u,b){this.q=u.split(\"n=\")[1]};\n" +
	"g.Url.prototype.get=function(k){return decodeURIComponent(this.q).split(\"\").reverse().join(\"\")};\n" +
	"var G=function(a,b,s){return s.split(\"\").reverse().join(\"\")};\n" +
	"var F=function(a,b,s){for(;;){}};\n" +
	"var use=function(a){a=F(1,2,G(3,4,a));return a};\n" +
	"var nn=function(a){var c=(new g.Url(a,!0)).get(\"n\");return c};\n" +
	"})(_yt_player);"

create_or_fail :: proc(t: ^testing.T, config: js.Config) -> ^Solver {
	solver, ok := solver_create(config)
	if !testing.expect(t, ok, "solver_create failed") {
		testing.fail_now(t)
	}
	return solver
}

@(test)
test_fake_player_end_to_end :: proc(t: ^testing.T) {
	config := js.config_default()
	config.timeout_ms = 5000
	solver := create_or_fail(t, config)
	defer solver_destroy(solver)
	tasks := []youtube.Solver_Task{
		{kind = .N, input = "abcdef"},
		{kind = .Sig, input = "123456789"},
	}
	results, err := youtube.solve_batch(make_context(solver), FAKE_PLAYER, tasks, context.temp_allocator)
	testing.expect_value(t, err, youtube.Youtube_Error.None)
	testing.expect_value(t, len(results), 2)
	testing.expect(t, results[0].ok, "n result should be ok")
	testing.expect_value(t, results[0].value, "fedcba")
	testing.expect(t, results[1].ok, "s result should be ok")
	testing.expect_value(t, results[1].value, "98765432")
}

@(test)
test_hostile_script_hits_time_limit :: proc(t: ^testing.T) {
	solver := create_or_fail(t, js.Config{timeout_ms = 150})
	defer solver_destroy(solver)
	hook_context := make_context(solver)
	testing.expect(t, hook_context.eval != nil, "hook installed")
	out, ok := hook_context.eval(hook_context.ctx, "while (true) {}", context.temp_allocator)
	testing.expect(t, !ok, "infinite loop must fail by timeout")
	testing.expect_value(t, out, "")
}

@(test)
test_hostile_player_hits_time_limit :: proc(t: ^testing.T) {
	solver := create_or_fail(t, js.Config{timeout_ms = 200})
	defer solver_destroy(solver)
	tasks := []youtube.Solver_Task{{kind = .Sig, input = "123456789"}}
	results, err := youtube.solve_batch(make_context(solver), HOSTILE_PLAYER, tasks, context.temp_allocator)
	testing.expect_value(t, err, youtube.Youtube_Error.Js)
	testing.expect_value(t, len(results), 1)
	testing.expect(t, !results[0].ok, "hostile player must not solve")
}

@(test)
test_memory_limit_stops_allocation_bomb :: proc(t: ^testing.T) {
	solver := create_or_fail(t, js.Config{memory_limit = 8 << 20, timeout_ms = 5000})
	defer solver_destroy(solver)
	hook_context := make_context(solver)
	bomb := "var a = []; for (var i = 0; i < 200000; i++) { a.push(new Array(1000).fill('xxxxxxxxxx')); }"
	out, ok := hook_context.eval(hook_context.ctx, bomb, context.temp_allocator)
	testing.expect(t, !ok, "allocation bomb must fail by memory limit")
	testing.expect_value(t, out, "")
}

@(test)
test_nil_solver_is_safe :: proc(t: ^testing.T) {
	out, ok := js_eval_hook(nil, "1 + 1", context.temp_allocator)
	testing.expect(t, !ok && len(out) == 0, "nil hook context never solves")
	empty := make_context(nil)
	testing.expect(t, empty.eval == nil, "nil solver wraps to no solver")
	solver_destroy(nil)
	zero: Solver
	solver_destroy(&zero)
}
