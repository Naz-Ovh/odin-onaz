package youtube

import "base:runtime"
import "core:strings"
import "core:testing"

FAKE_PLAYER :: "var _yt_player={};(function(g){var window=this;\n" +
	"g.Url=function(u,b){this.q=u.split(\"n=\")[1]};\n" +
	"g.Url.prototype.get=function(k){return decodeURIComponent(this.q).split(\"\").reverse().join(\"\")};\n" +
	"var G=function(a,b,s){return s.split(\"\").reverse().join(\"\")};\n" +
	"var F=function(a,b,s){return s.slice(0,-1)};\n" +
	"var use=function(a){a=F(1,2,G(3,4,a));return a};\n" +
	"var nn=function(a){var c=(new g.Url(a,!0)).get(\"n\");return c};\n" +
	"navigator.userAgent.indexOf(\"x\");document.createElement(\"div\").style.x=1;\n" +
	"})(_yt_player);"

@(test)
test_scan_player_names :: proc(t: ^testing.T) {
	n_class, sig_call, ok := scan_player_names(FAKE_PLAYER, context.temp_allocator)
	testing.expect(t, ok, "scan failed")
	testing.expect_value(t, n_class, "g.Url")
	testing.expect_value(t, sig_call, "F(1,2,G(3,4,s))")
}

@(test)
test_patch_player :: proc(t: ^testing.T) {
	patched, ok := patch_player(FAKE_PLAYER, "g.Ab", "F(1,2,G(3,4,s))", context.temp_allocator)
	testing.expect(t, ok, "patch failed")
	testing.expect(t, strings.contains(patched, ";g.$$fdm={sig:function(s){return F(1,2,G(3,4,s))}"), "exports mismatch")
	testing.expect(t, strings.contains(patched, "(new g.Ab(\"https://r1---sn.googlevideo.com/videoplayback?n=\""), "n export mismatch")
	testing.expect(t, strings.contains(patched, "})(_yt_player);\n}\n"), "closure end mismatch")
	testing.expect(t, strings.contains(patched, "function fdmBatch(json)"), "batch epilogue missing")
	testing.expect(t, strings.contains(patched, "with (__fdmScope) {"), "with scope missing")
	_, missing := patch_player("var x=1;", "g.Ab", "F(s)", context.temp_allocator)
	testing.expect(t, !missing, "patch without closure end should fail")
}

@(test)
test_check_solved :: proc(t: ^testing.T) {
	task := Solver_Task{kind = .N, input = "abc"}
	testing.expect(t, !check_solved(task, "abc"), "unchanged should fail")
	testing.expect(t, !check_solved(task, ""), "empty should fail")
	testing.expect(t, !check_solved(task, "enhanced_except_x"), "enhanced_except should fail")
	testing.expect(t, check_solved(task, "xyz"), "xyz should pass")
}

Mock_Solver :: struct {
	calls:     int,
	last_script: string,
}

mock_eval :: proc(ctx: rawptr, script: string, allocator: runtime.Allocator) -> (string, bool) {
	mock := (^Mock_Solver)(ctx)
	mock.calls += 1
	mock.last_script = script
	if strings.contains(script, "SSS=") {
		result, _ := strings.clone("[{\"ok\":\"SOLVEDSIG\"},{\"ok\":\"solvedn1\"},{\"ok\":\"solvedn2\"}]", allocator)
		return result, true
	}
	if strings.contains(script, "abcdef") {
		result, _ := strings.clone("[{\"ok\":\"fedcba\"},{\"ok\":\"98765432\"}]", allocator)
		return result, true
	}
	result, _ := strings.clone("[{\"err\":\"boom\"}]", allocator)
	return result, true
}

@(test)
test_solve_batch_with_mock_hook :: proc(t: ^testing.T) {
	mock: Mock_Solver
	solver := Solver_Context{ctx = rawptr(&mock), eval = mock_eval}
	tasks := []Solver_Task{
		{kind = .N, input = "abcdef"},
		{kind = .Sig, input = "123456789"},
	}
	results, err := solve_batch(solver, FAKE_PLAYER, tasks, context.temp_allocator)
	testing.expect_value(t, err, Youtube_Error.None)
	testing.expect_value(t, len(results), 2)
	testing.expect(t, results[0].ok, "n result should be ok")
	testing.expect_value(t, results[0].value, "fedcba")
	testing.expect(t, results[1].ok, "s result should be ok")
	testing.expect_value(t, results[1].value, "98765432")
	testing.expect_value(t, mock.calls, 1)
	testing.expect(t, strings.contains(mock.last_script, "fdmBatch("), "script should call fdmBatch")
	testing.expect(t, strings.contains(mock.last_script, "g.$$fdm"), "script should carry exports")
	testing.expect(t, strings.contains(mock.last_script, "with (__fdmScope)"), "script should carry with scope")

	no_solver := Solver_Context{}
	results2, err2 := solve_batch(no_solver, FAKE_PLAYER, tasks, context.temp_allocator)
	testing.expect_value(t, err2, Youtube_Error.No_Player)
	testing.expect_value(t, len(results2), 2)
	testing.expect(t, !results2[0].ok, "no-solver result should fail")

	bad_tasks := []Solver_Task{{kind = .N, input = "zzz"}}
	results3, err3 := solve_batch(solver, FAKE_PLAYER, bad_tasks, context.temp_allocator)
	testing.expect_value(t, err3, Youtube_Error.None)
	testing.expect(t, !results3[0].ok, "error answer should fail")
	testing.expect_value(t, results3[0].error, "not solved: boom")
}