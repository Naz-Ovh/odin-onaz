package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:time"
import "onaz:ono"
import "onaz:ono/middleware"
import task "onaz:task/async"

// PAGE is the browser page, served at /.
PAGE :: #load("page.html", string)

// State is the app state; these routes need no shared state.
State :: struct {}

// Wait_Out is the answer of /wait/:ms and /blocked/:ms: the asked and measured waits in milliseconds.
Wait_Out :: struct {
	ms:         i64,
	elapsed_ms: i64,
}

// Quick_Out is the answer of /quick.
Quick_Out :: struct {
	quick: bool,
}

// Report_Out is the answer of /report: both heavy parts and the measured time in milliseconds.
Report_Out :: struct {
	a:     int,
	b:     int,
	total: int,
	ms:    i64,
}

// page serves the async report page at /.
page :: proc(c: ^ono.Ctx(State)) -> ono.Res {
	return ono.html(200, PAGE)
}

// Many_Out is the answer of /many: how many waits ran at the same time, and the measured milliseconds.
Many_Out :: struct {
	waits: int,
	ms:    i64,
}

// quick answers at once on the loop thread.
quick :: proc(c: ^ono.Ctx(State)) -> ono.Res {
	return ono.json(c, 200, Quick_Out{quick = true})
}

// wait_async sleeps with task.sleep and answers with the measured milliseconds.
wait_async :: proc(c: ^ono.Ctx(State)) -> ono.Res {
	ms := ono.param_i64(c, "ms") or_return
	ono.guard(ms >= 1 && ms <= 10000, 400, "ms must be 1..10000") or_return
	started := time.tick_now()
	task.sleep(time.Duration(ms) * time.Millisecond)
	elapsed := i64(time.tick_since(started) / time.Millisecond)
	return ono.json(c, 200, Wait_Out{ms = ms, elapsed_ms = elapsed})
}

// many starts 100 waits of two seconds at the same time and answers when all are over.
many :: proc(c: ^ono.Ctx(State)) -> ono.Res {
	started := time.tick_now()
	waits: [100]task.Task(task.None)
	for &wait in waits {
		wait = task.async(task.sleep, 2 * time.Second)
	}
	for wait in waits {
		task.await(wait)
	}
	elapsed := i64(time.tick_since(started) / time.Millisecond)
	return ono.json(c, 200, Many_Out{waits = len(waits), ms = elapsed})
}

// blocked is the WRONG way: time.sleep on the loop thread stops every other request of this loop.
blocked :: proc(c: ^ono.Ctx(State)) -> ono.Res {
	ms := ono.param_i64(c, "ms") or_return
	ono.guard(ms >= 1 && ms <= 3000, 400, "ms must be 1..3000") or_return
	started := time.tick_now()
	time.sleep(time.Duration(ms) * time.Millisecond) // WRONG way: this stops the loop.
	elapsed := i64(time.tick_since(started) / time.Millisecond)
	return ono.json(c, 200, Wait_Out{ms = ms, elapsed_ms = elapsed})
}

// report_part is one heavy part: it blocks its thread-pool thread for ms, then returns value squared.
report_part :: proc(ms: int, value: int) -> int {
	time.sleep(time.Duration(ms) * time.Millisecond)
	return value * value
}

// report runs both heavy parts at the same time with task.thread and answers with the result and milliseconds.
report :: proc(c: ^ono.Ctx(State)) -> ono.Res {
	started := time.tick_now()
	a := task.thread(report_part, 300, 7)
	b := task.thread(report_part, 300, 8)
	av := task.await(a)
	bv := task.await(b)
	elapsed := i64(time.tick_since(started) / time.Millisecond)
	return ono.json(c, 200, Report_Out{a = av, b = bv, total = av + bv, ms = elapsed})
}

// setup registers the page, /quick, /wait/:ms, /many, /report and the wrong-way /blocked/:ms routes.
setup :: proc(app: ^ono.App(State)) {
	ono.get(app, "/", page)
	ono.get(app, "/quick", quick)
	ono.get_async(app, "/wait/:ms", wait_async)
	ono.get_async(app, "/many", many)
	ono.get_async(app, "/report", report)
	ono.get(app, "/blocked/:ms", blocked) // WRONG way on purpose: see the blocked handler.
}

// main serves async_report on port 8089, or on the first argument as port, on one loop.
main :: proc() {
	port := 8089
	if len(os.args) > 1 {
		parsed, ok := strconv.parse_int(os.args[1])
		if !ok || parsed < 0 || parsed > 65535 {
			fmt.eprintln("usage: async_report [port]")
			return
		}
		port = parsed
	}
	app := ono.app_init(State, State{})
	defer ono.app_destroy(&app)
	// Log every request in one short line. The lines are written at most 4 seconds later.
	ono.use(&app, middleware.Access_Log{fields = {.Method, .Path, .Status, .Duration}})
	setup(&app)
	fmt.printfln("async_report: open http://127.0.0.1:%d in a browser, Ctrl+C stops the server", port)
	if err := ono.listen(&app, "127.0.0.1", port, loops = 1); err != .None {
		fmt.eprintln("server stopped:", err, ono.app_error(&app))
	}
}
