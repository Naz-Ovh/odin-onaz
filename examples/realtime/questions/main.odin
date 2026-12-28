package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import "onaz:ono"
import "onaz:ono/middleware"
import "onaz:ono/realtime"
import pool "onaz:task/work_pool"

// PAGE is the browser page, served at /.
PAGE :: #load("page.html", string)

// State is the app state; pending answers live in the route, jobs in the pool.
State :: struct {}

// Ask_In is one question: text to echo, fail for an error answer, slow for a late answer.
Ask_In :: struct {
	text:       string,
	fail, slow: bool,
}

// Reply is the data of a successful answer.
Reply :: struct {
	text: string,
}

// Job is one slow question on the pool; its text is owned by the job on the heap allocator.
Job :: struct {
	work:   pool.Work,
	answer: realtime.Answer,
	text:   string,
}

// jobs is the two-thread pool that answers slow questions from worker threads.
jobs: pool.Pool

// page serves the questions page at /.
page :: proc(c: ^ono.Ctx(State)) -> ono.Res {
	return ono.html(200, PAGE)
}

// check_ask refuses an empty or over-long text before the handler runs.
check_ask :: proc(v: ^Ask_In) -> realtime.Error {
	if len(v.text) < 1 || len(v.text) > 100 {
		return realtime.Error{code = "invalid", message = "text must be 1..100 bytes"}
	}
	return {}
}

// run_job answers one slow question on a pool thread after a short wait.
run_job :: proc(w: ^pool.Work) {
	job := cast(^Job)w.data
	time.sleep(250 * time.Millisecond)
	_ = realtime.answer(job.answer, Reply{text = job.text})
	delete(job.text, runtime.heap_allocator())
	free(job, runtime.heap_allocator())
}

// on_ask answers at once, with an error, or late from a pool thread when slow is set.
on_ask :: proc(ws: ^ono.Ws(State), v: Ask_In) -> (Reply, realtime.Error) {
	if v.fail {
		return {}, realtime.Error{code = "nope", message = "could not do it"}
	}
	if !v.slow {
		return Reply{text = v.text}, {}
	}
	answer, ok := realtime.answer_later(ws)
	if !ok {
		return {}, realtime.Error{code = "busy", message = "too many questions waiting"}
	}
	job := new(Job, runtime.heap_allocator())
	if job == nil {
		_ = realtime.answer_error(answer, "internal", "out of memory")
		return {}, {}
	}
	text, terr := strings.clone(v.text, runtime.heap_allocator())
	if terr != nil {
		free(job, runtime.heap_allocator())
		_ = realtime.answer_error(answer, "internal", "out of memory")
		return {}, {}
	}
	job^ = Job{answer = answer, text = text}
	job.work = {run = run_job, data = job}
	if pool.pool_submit(&jobs, &job.work) != .None {
		delete(text, runtime.heap_allocator())
		free(job, runtime.heap_allocator())
		_ = realtime.answer_error(answer, "busy", "worker is busy")
	}
	return {}, {} // The late answer replaces this return value.
}

// setup starts the pool and registers the page and the ask route; false when the pool refuses.
setup :: proc(app: ^ono.App(State)) -> bool {
	if pool.pool_init(&jobs, {max_threads = 2, max_waiting = 16}) != .None {
		return false
	}
	ono.get(app, "/", page)
	realtime.events(app, "/live", realtime.Events(State) {
		on                 = {realtime.ask_checked("ask", on_ask, check_ask)},
		max_open_questions = 4,
		limit              = {messages_per_second = 20, bytes_per_second = 8192, action = .Drop},
	})
	return true
}

// main serves the questions on port 8080, or on the first argument as port.
main :: proc() {
	port := 8080
	if len(os.args) > 1 {
		parsed, ok := strconv.parse_int(os.args[1])
		if !ok || parsed < 0 || parsed > 65535 {
			fmt.eprintln("usage: questions [port]")
			return
		}
		port = parsed
	}
	app := ono.app_init(State, State{})
	defer ono.app_destroy(&app)
	// Log every request in one short line. The lines are written at most 4 seconds later.
	ono.use(&app, middleware.Access_Log{fields = {.Method, .Path, .Status, .Duration}})
	if !setup(&app) {
		fmt.eprintln("questions: work pool did not start")
		return
	}
	defer pool.pool_destroy(&jobs)
	fmt.printfln("questions: open http://127.0.0.1:%d in a browser, Ctrl+C stops the server", port)
	if err := ono.listen(&app, "127.0.0.1", port, loops = 2); err != .None {
		fmt.eprintln("server stopped:", err, ono.app_error(&app))
	}
}
