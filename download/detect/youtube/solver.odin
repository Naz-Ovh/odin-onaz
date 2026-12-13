package youtube

import "base:runtime"
import json "core:encoding/json"
import "core:strings"

// Injectable JS solver seam. The player JS challenge (signature s and
// throttle n) is solved by building the exact patched-player script
// from crates/fdm-youtube/src/solver/ (stub + with-scope + exports +
// fdmBatch epilogue) and handing it to Js_Eval_Hook. Wave 9 plugs
// onaz:js QuickJS directly into Js_Eval_Hook: one eval of the patched
// player plus a fdmBatch(...) call, returning the JSON answer string.

// Js_Eval_Hook evaluates script and returns its string result.
Js_Eval_Hook :: proc(ctx: rawptr, script: string, allocator: runtime.Allocator) -> (result: string, ok: bool)

// Solver_Context carries the hook state (nil eval = no solver).
Solver_Context :: struct {
	ctx:  rawptr,
	eval: Js_Eval_Hook,
}

// Solver_Task_Kind is the kind of one solver task.
Solver_Task_Kind :: enum {
	N,
	Sig,
}

// Solver_Task is one n or s computation.
Solver_Task :: struct {
	kind:  Solver_Task_Kind,
	input: string,
}

// Solver_Result is one task's answer.
Solver_Result :: struct {
	value: string,
	ok:    bool,
	error: string,
}

task_kind_name :: proc "contextless" (kind: Solver_Task_Kind) -> string {
	switch kind {
	case .N:
		return "n"
	case .Sig:
		return "s"
	}
	return "n"
}

STUB_JS :: "var __fdmH = {\n" +
	"  get: function (t, k) {\n" +
	"    if (k === Symbol.toPrimitive) return function (h) { return h === \"number\" ? 0 : \"\"; };\n" +
	"    if (k === \"toString\" || k === \"valueOf\") return function () { return \"\"; };\n" +
	"    if (k === Symbol.iterator || k === \"then\") return undefined;\n" +
	"    if (k === \"length\") return 0;\n" +
	"    return __fdmP;\n" +
	"  },\n" +
	"  set: function () { return true; },\n" +
	"  apply: function () { return __fdmP; },\n" +
	"  construct: function () { return __fdmP; },\n" +
	"  has: function () { return false; }\n" +
	"};\n" +
	"var __fdmP = new Proxy(function () {}, __fdmH);\n" +
	"var __fdmScope = new Proxy({}, {\n" +
	"  has: function (t, k) { return typeof k === \"string\" && !(k in globalThis); },\n" +
	"  get: function (t, k) { return k === Symbol.unscopables ? undefined : __fdmP; },\n" +
	"  set: function (t, k, v) { globalThis[k] = v; return true; }\n" +
	"});\n" +
	"var window = globalThis, self = globalThis, document = __fdmP, navigator = __fdmP, location = __fdmP;\n"

PLAYER_END :: "})(_yt_player)"

BATCH_EPILOGUE :: "\n" +
	"function fdmBatch(json) {\n" +
	"  var tasks = JSON.parse(json), out = [], f = _yt_player.$$fdm;\n" +
	"  for (var i = 0; i < tasks.length; i++) {\n" +
	"    try {\n" +
	"      var r = tasks[i][0] === \"n\" ? f.n(tasks[i][1]) : f.sig(tasks[i][1]);\n" +
	"      out.push(typeof r === \"string\" ? { ok: r } : { err: \"result is \" + typeof r });\n" +
	"    } catch (e) {\n" +
	"      out.push({ err: String(e) });\n" +
	"    }\n" +
	"  }\n" +
	"  return JSON.stringify(out);\n" +
	"}\n" +
	"typeof _yt_player.$$fdm\n"

skip_js_space :: proc "contextless" (js: string, i: int) -> int {
	j := i
	for j < len(js) && (js[j] == ' ' || js[j] == '\t' || js[j] == '\n' || js[j] == '\r') {
		j += 1
	}
	return j
}

scan_ident :: proc "contextless" (js: string, start: int) -> (name: string, end: int, ok: bool) {
	if start >= len(js) || !is_js_word_byte(js[start]) {
		return "", start, false
	}
	e := start
	for e < len(js) && is_js_word_byte(js[e]) {
		e += 1
	}
	return js[start:e], e, true
}

scan_digits :: proc "contextless" (js: string, start: int) -> (end: int, ok: bool) {
	end = start
	for end < len(js) && is_digit_byte(js[end]) {
		end += 1
	}
	return end, end > start
}

match_at :: proc "contextless" (s: string, at: int, lit: string) -> bool {
	if at < 0 || at + len(lit) > len(s) {
		return false
	}
	return s[at:at + len(lit)] == lit
}

// scan_n_class finds: =\s*\(new\s+(g\.[\w$]+)\([\w$]+,\s*!0\)\)\.get\("n"\)
scan_n_class :: proc "contextless" (js: string) -> (string, bool) {
	for i in 0 ..< len(js) {
		if js[i] != '=' {
			continue
		}
		j := skip_js_space(js, i + 1)
		if !match_at(js, j, "(new") {
			continue
		}
		j += 4
		after_space := skip_js_space(js, j)
		if after_space == j {
			continue
		}
		j = after_space
		if !match_at(js, j, "g.") {
			continue
		}
		class_start := j
		j += 2
		word_start := j
		for j < len(js) && is_js_word_byte(js[j]) {
			j += 1
		}
		if j == word_start || j >= len(js) || js[j] != '(' {
			continue
		}
		captured := js[class_start:j]
		j += 1
		_, arg_end, arg_ok := scan_ident(js, j)
		if !arg_ok {
			continue
		}
		j = arg_end
		if j >= len(js) || js[j] != ',' {
			continue
		}
		j = skip_js_space(js, j + 1)
		if !match_at(js, j, "!0)).get(\"n\")") {
			continue
		}
		return captured, true
	}
	return "", false
}

// scan_sig_call finds the signature call and builds it with s as input:
// ([\w$]+)\s*=\s*([\w$]+)\((\d+,\s*\d+,\s*[\w$]+)\((\d+,\s*\d+),\s*\1\)\)
scan_sig_call :: proc(js: string, allocator: runtime.Allocator) -> (string, bool) {
	for start in 0 ..< len(js) {
		if !is_js_word_byte(js[start]) {
			continue
		}
		if start > 0 && is_js_word_byte(js[start - 1]) {
			continue
		}
		id1, end1, ok1 := scan_ident(js, start)
		if !ok1 {
			continue
		}
		j := skip_js_space(js, end1)
		if j >= len(js) || js[j] != '=' {
			continue
		}
		j = skip_js_space(js, j + 1)
		id2, end2, ok2 := scan_ident(js, j)
		if !ok2 {
			continue
		}
		j = end2
		if j >= len(js) || js[j] != '(' {
			continue
		}
		j += 1
		g3_start := j
		d1_end, d1_ok := scan_digits(js, j)
		if !d1_ok {
			continue
		}
		j = d1_end
		if j >= len(js) || js[j] != ',' {
			continue
		}
		j = skip_js_space(js, j + 1)
		d2_end, d2_ok := scan_digits(js, j)
		if !d2_ok {
			continue
		}
		j = d2_end
		if j >= len(js) || js[j] != ',' {
			continue
		}
		j = skip_js_space(js, j + 1)
		_, id3_end, id3_ok := scan_ident(js, j)
		if !id3_ok {
			continue
		}
		j = id3_end
		g3 := js[g3_start:j]
		if j >= len(js) || js[j] != '(' {
			continue
		}
		j += 1
		g4_start := j
		d3_end, d3_ok := scan_digits(js, j)
		if !d3_ok {
			continue
		}
		j = d3_end
		if j >= len(js) || js[j] != ',' {
			continue
		}
		j = skip_js_space(js, j + 1)
		d4_end, d4_ok := scan_digits(js, j)
		if !d4_ok {
			continue
		}
		j = d4_end
		g4 := js[g4_start:j]
		if j >= len(js) || js[j] != ',' {
			continue
		}
		j = skip_js_space(js, j + 1)
		if !match_at(js, j, id1) {
			continue
		}
		j += len(id1)
		if !match_at(js, j, "))") {
			continue
		}
		b := strings.builder_make(allocator)
		strings.write_string(&b, id2)
		strings.write_byte(&b, '(')
		strings.write_string(&b, g3)
		strings.write_byte(&b, '(')
		strings.write_string(&b, g4)
		strings.write_string(&b, ",s))")
		return strings.to_string(b), true
	}
	return "", false
}

// scan_player_names returns IDM's n class and signature call for js.
scan_player_names :: proc(js: string, allocator: runtime.Allocator) -> (n_class: string, sig_call: string, ok: bool) {
	class_found, class_ok := scan_n_class(js)
	if !class_ok {
		return "", "", false
	}
	call_found, call_ok := scan_sig_call(js, allocator)
	if !call_ok {
		return "", "", false
	}
	return clone_str(class_found, allocator), call_found, true
}

// patch_player inserts the exports inside the player's closure.
patch_player :: proc(js: string, n_class: string, sig_call: string, allocator: runtime.Allocator) -> (string, bool) {
	end := strings.last_index(js, PLAYER_END)
	if end < 0 {
		return "", false
	}
	b := strings.builder_make(allocator)
	strings.write_string(&b, STUB_JS)
	strings.write_string(&b, "with (__fdmScope) {\n")
	strings.write_string(&b, js[:end])
	strings.write_string(&b, ";g.$$fdm={sig:function(s){return ")
	strings.write_string(&b, sig_call)
	strings.write_string(&b, "},n:function(n){return (new ")
	strings.write_string(&b, n_class)
	strings.write_string(&b, "(\"https://r1---sn.googlevideo.com/videoplayback?n=\"+encodeURIComponent(n),!0)).get(\"n\")}};")
	strings.write_string(&b, js[end:])
	strings.write_string(&b, "\n}\n")
	strings.write_string(&b, BATCH_EPILOGUE)
	return strings.to_string(b), true
}

// check_solved rejects empty, unchanged and enhanced_except answers.
check_solved :: proc(task: Solver_Task, value: string) -> bool {
	if len(value) == 0 || value == task.input {
		return false
	}
	if strings.has_prefix(value, "enhanced_except") {
		return false
	}
	return true
}

// solve_batch runs all tasks through the hook in one patched-player
// eval. Results align with tasks.
@(require_results)
solve_batch :: proc(solver: Solver_Context, player_js: string, tasks: []Solver_Task, allocator: runtime.Allocator) -> ([]Solver_Result, Youtube_Error) {
	results := make([dynamic]Solver_Result, 0, allocator)
	for _ in tasks {
		append(&results, Solver_Result{})
	}
	if solver.eval == nil {
		for i in 0 ..< len(results) {
			results[i].error = error_string(.No_Player)
		}
		return results[:], .No_Player
	}
	n_class, sig_call, scan_ok := scan_player_names(player_js, context.temp_allocator)
	if !scan_ok {
		for i in 0 ..< len(results) {
			results[i].error = format_error(.Player_Scan, "IDM's solver regexes do not match this player", allocator)
		}
		return results[:], .Player_Scan
	}
	patched, patch_ok := patch_player(player_js, n_class, sig_call, context.temp_allocator)
	if !patch_ok {
		for i in 0 ..< len(results) {
			results[i].error = format_error(.Player_Scan, "player closure end not found", allocator)
		}
		return results[:], .Player_Scan
	}
	task_pairs := make([][2]string, len(tasks), context.temp_allocator)
	for task, i in tasks {
		task_pairs[i] = [2]string{task_kind_name(task.kind), task.input}
	}
	tasks_data, merr := json.marshal(task_pairs, {}, context.temp_allocator)
	if merr != nil {
		for i in 0 ..< len(results) {
			results[i].error = error_string(.Js)
		}
		return results[:], .Js
	}
	quoted, qerr := json.marshal(string(tasks_data), {}, context.temp_allocator)
	if qerr != nil {
		for i in 0 ..< len(results) {
			results[i].error = error_string(.Js)
		}
		return results[:], .Js
	}
	script_b := strings.builder_make(context.temp_allocator)
	strings.write_string(&script_b, patched)
	strings.write_string(&script_b, "fdmBatch(")
	strings.write_string(&script_b, string(quoted))
	strings.write_string(&script_b, ")")
	script := strings.to_string(script_b)
	out_text, eval_ok := solver.eval(solver.ctx, script, context.temp_allocator)
	if !eval_ok {
		for i in 0 ..< len(results) {
			results[i].error = error_string(.Js)
		}
		return results[:], .Js
	}
	answers, perr := json.parse_string(out_text, .JSON, true, context.temp_allocator)
	if perr != .None {
		for i in 0 ..< len(results) {
			results[i].error = format_error(.Unsolved, "bad solver output", allocator)
		}
		return results[:], .Unsolved
	}
	defer json.destroy_value(answers, context.temp_allocator)
	arr, is_arr := answers.(json.Array)
	if !is_arr {
		for i in 0 ..< len(results) {
			results[i].error = format_error(.Unsolved, "bad solver output", allocator)
		}
		return results[:], .Unsolved
	}
	for i in 0 ..< len(tasks) {
		if i >= len(arr) {
			results[i].error = format_error(.Unsolved, "missing answer", allocator)
			continue
		}
		answer := arr[i]
		if value, has_value := jtext(jget(answer, "ok")); has_value {
			if check_solved(tasks[i], value) {
				results[i].value = clone_str(value, allocator)
				results[i].ok = true
			} else {
				results[i].error = format_error(.Unsolved, "unchanged or empty answer", allocator)
			}
			continue
		}
		err_text, has_err := jtext(jget(answer, "err"))
		if has_err {
			results[i].error = format_error(.Unsolved, err_text, allocator)
		} else if raw, is_str := jget(answer, "ok").(json.String); is_str && len(raw) == 0 {
			results[i].error = format_error(.Unsolved, "empty answer", allocator)
		} else {
			results[i].error = format_error(.Unsolved, "missing answer", allocator)
		}
	}
	return results[:], .None
}

// solve_one solves a single task.
solve_one :: proc(solver: Solver_Context, player_js: string, task: Solver_Task, allocator: runtime.Allocator) -> (string, bool) {
	results, _ := solve_batch(solver, player_js, []Solver_Task{task}, allocator)
	if len(results) == 0 || !results[0].ok {
		return "", false
	}
	return results[0].value, true
}