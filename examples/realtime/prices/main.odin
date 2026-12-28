package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:sync"
import "core:thread"
import "core:time"
import "onaz:ono"
import "onaz:ono/middleware"
import "onaz:ono/realtime"

// PAGE is the browser page, served at /.
PAGE :: #load("page.html", string)
SYMS :: [4]string{"AAPL", "MSFT", "GOOG", "AMZN"} // Symbols, in the same order as TOPICS.
TOPICS :: [4]string{"prices/AAPL", "prices/MSFT", "prices/GOOG", "prices/AMZN"} // Price topic per symbol.
START_CENTS :: [4]i64{27155, 41204, 14120, 19840} // First price of each symbol in cents.
// State is the shared price table, written by the publisher thread under mu.
State :: struct {
	mu: sync.Mutex, stopped: bool,
	interval_ms: int, seed: u32,
	cents: [4]i64,
}

// Price is one tick in cents.
Price :: struct { cents: i64 }

// Msg is one plain error text.
Msg :: struct { text: string }

// Join_In subscribes to one price topic; since is the last kept sequence, 0 for a newcomer.
Join_In :: struct { topic: string, since: u64 }

// make_state returns the starting state of the demo.
make_state :: proc() -> State { return State{interval_ms = 200, seed = 1234567, cents = START_CENTS} }

// page serves the prices page at /.
page :: proc(c: ^ono.Ctx(State)) -> ono.Res { return ono.html(200, PAGE) }

// sym_index returns the index of a topic in TOPICS, or -1.
sym_index :: proc(topic: string) -> int {
	for sym_topic, i in TOPICS {
		if sym_topic == topic { return i }
	}
	return -1
}

// stopped_now reads the publisher stop flag under the state mutex.
stopped_now :: proc(st: ^State) -> bool {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	return st.stopped
}

// publisher publishes one random walk tick per symbol per interval until stopped.
publisher :: proc(data: rawptr) {
	app := cast(^ono.App(State))data
	st := &app.state
	topics := TOPICS
	syms := SYMS
	for {
		sync.mutex_lock(&st.mu)
		stopped, interval := st.stopped, st.interval_ms
		sync.mutex_unlock(&st.mu)
		if stopped {
			return
		}
		for i in 0 ..< 4 {
			sync.mutex_lock(&st.mu)
			st.seed = st.seed * 1664525 + 1013904223
			st.cents[i] += i64(st.seed >> 24) % 61 - 30
			if st.cents[i] < 100 { st.cents[i] = 100 }
			tick := Price{cents = st.cents[i]}
			sync.mutex_unlock(&st.mu)
			_ = realtime.publish(app, topics[i], "tick", tick, syms[i])
		}
		for waited := 0; waited < interval; {
			if stopped_now(st) {
				return
			}
			time.sleep(10 * time.Millisecond)
			waited += 10
		}
	}
}

// begin_publisher starts the publisher thread for app.
begin_publisher :: proc(app: ^ono.App(State)) -> ^thread.Thread {
	return thread.create_and_start_with_data(rawptr(app), publisher)
}

// end_publisher stops the publisher thread and waits for it; call before app_destroy.
end_publisher :: proc(app: ^ono.App(State), th: ^thread.Thread) {
	sync.mutex_lock(&app.state.mu)
	app.state.stopped = true
	sync.mutex_unlock(&app.state.mu)
	if th != nil {
		thread.join(th)
		thread.destroy(th)
	}
}

// on_join subscribes the connection to one symbol topic with replay since its last sequence.
on_join :: proc(ws: ^ono.Ws(State), v: Join_In) {
	if sym_index(v.topic) < 0 {
		_ = realtime.emit(ws, "error", Msg{text = "unknown symbol"})
		return
	}
	since: Maybe(u64)
	if v.since > 0 {
		since = v.since
	}
	switch realtime.join(ws, v.topic, since) {
	case .Joined, .Joined_Gap:
	case .Full, .Invalid, .Closed, .Unavailable:
		_ = realtime.emit(ws, "error", Msg{text = "could not join this symbol"})
	}
}

// setup registers the page, the price topics and the live route on app.
setup :: proc(app: ^ono.App(State)) {
	ono.get(app, "/", page)
	// .Newest with the symbol as key: a slow page holds only the newest price of each symbol.
	realtime.topic(app, "prices/*", realtime.Topic{history = 32, recent = 1, slow = .Newest, max_topics = 64})
	realtime.events(app, "/live", realtime.Events(State) {
		on = {realtime.on("join", on_join)},
		limit = {messages_per_second = 60, action = .Drop},
	}, ono.Ws_Options{max_waiting = 2048})
}

// main serves the prices on port 8080, or on the first argument as port.
main :: proc() {
	port := 8080
	if len(os.args) > 1 {
		parsed, ok := strconv.parse_int(os.args[1])
		if !ok || parsed < 0 || parsed > 65535 {
			fmt.eprintln("usage: prices [port]")
			return
		}
		port = parsed
	}
	app := ono.app_init(State, make_state())
	defer ono.app_destroy(&app)
	// Log every request in one short line. The lines are written at most 4 seconds later.
	ono.use(&app, middleware.Access_Log{fields = {.Method, .Path, .Status, .Duration}})
	setup(&app)
	th := begin_publisher(&app)
	defer end_publisher(&app, th)
	fmt.printfln("prices: open http://127.0.0.1:%d in a browser, Ctrl+C stops the server", port)
	if err := ono.listen(&app, "127.0.0.1", port, loops = 2); err != .None {
		fmt.eprintln("server stopped:", err, ono.app_error(&app))
	}
}
