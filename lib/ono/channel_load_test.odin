package ono

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:net/sse"

// The load test: senders on their own threads and on a loop, clients that stay, clients that come
// and go, and a second channel that is made and destroyed all the while. Every client that stayed
// gets every event once, in the order of its sender.

@(private = "file")
LOAD_SENDERS :: 3 // The last one is a handler on a loop.

@(private = "file")
LOAD_EVENTS :: 600

@(private = "file")
LOAD_EARLY :: 6

@(private = "file")
LOAD_LATE :: 6

@(private = "file")
LOAD_CHURNERS :: 4

@(private = "file")
Load_T :: struct {
	app:    ^App(Live_T),
	port:   int,
	sent:   [LOAD_SENDERS]int, // Atomic.
	stop:   int, // Atomic.
	mu:     sync.Mutex,
	recent: [8]Live(Live_T),
	at:     int,
}

@(private = "file")
load_t_send :: proc(ch: ^Channel, sender, n: int) {
	data_buf, id_buf: [32]u8
	data := fmt.bprintf(data_buf[:], "%d:%d", sender, n)
	id := fmt.bprintf(id_buf[:], "%d-%d", sender, n)
	_ = channel_send(ch, sse.Event{data = data, id = id, has_id = true})
}

@(private = "file")
load_t_sender :: proc(load: ^Load_T, sender: int) {
	for n in 0 ..< LOAD_EVENTS {
		load_t_send(load.app.state.channel, sender, n)
		sync.atomic_add(&load.sent[sender], 1)
		if n % 16 == 0 {
			time.sleep(time.Millisecond)
		}
	}
}

// load_t_handler_sender drives the sender that runs on a loop.
@(private = "file")
load_t_handler_sender :: proc(load: ^Load_T) {
	c, ok := client_dial(load.port)
	if !ok {
		return
	}
	defer client_close(&c)
	body: [8]u8
	for n in 0 ..< LOAD_EVENTS {
		buf: [96]u8
		request := fmt.bprintf(buf[:], "GET /say/%d HTTP/1.1\r\nHost: x\r\n\r\n", n)
		if !client_send_str(&c, request) {
			return
		}
		if status, _, rok := wire_read_answer(&c, body[:]); !rok || status != 200 {
			return
		}
		sync.atomic_add(&load.sent[LOAD_SENDERS - 1], 1)
	}
}

// load_t_churn connects, reads a little and leaves, again and again.
@(private = "file")
load_t_churn :: proc(load: ^Load_T) {
	for round := 0; sync.atomic_load(&load.stop) == 0; round += 1 {
		c, ok := client_dial(load.port)
		if !ok {
			return
		}
		resume := "Last-Event-ID: 0-5\r\n" if round % 2 == 0 else ""
		buf: [128]u8
		if client_send_str(&c, fmt.bprintf(buf[:], "GET /feed HTTP/1.1\r\nHost: x\r\n%s\r\n", resume)) {
			line: [256]u8
			for _ in 0 ..< 1 + round % 7 {
				if _, rok := client_read_line(&c, line[:]); !rok {
					break
				}
			}
		}
		client_close(&c)
	}
}

// load_t_side makes a channel, lets recent streams join it, sends and destroys it.
@(private = "file")
load_t_side :: proc(load: ^Load_T) {
	for sync.atomic_load(&load.stop) == 0 {
		side, ok := channel_make(load.app, Channel_Options{history = 4})
		if !ok {
			return
		}
		sync.mutex_lock(&load.mu)
		recent := load.recent
		sync.mutex_unlock(&load.mu)
		_ = channel_send(side, sse.Event{event = "side", data = "a", id = "1", has_id = true})
		for live in recent {
			_ = channel_join(side, live, "0")
		}
		_ = channel_send(side, sse.Event{event = "side", data = "b"})
		channel_destroy(side)
		time.sleep(2 * time.Millisecond)
	}
}

// load_t_check reads until every sender has delivered all its events, in order.
@(private = "file")
load_t_check :: proc(t: ^testing.T, cl: ^Channel_T_Client, name: int) {
	next: [LOAD_SENDERS]int
	done := 0
	read := 0
	for done < LOAD_SENDERS * LOAD_EVENTS {
		last, ok := live_t_chunk(&cl.c, &cl.body)
		if !ok || last {
			testing.expectf(t, false, "client %d: the stream ended after %v", name, next)
			return
		}
		text := strings.to_string(cl.body)
		for {
			end := strings.index(text[read:], "\n\n")
			if end < 0 {
				break
			}
			block := text[read:read + end]
			read += end + 2
			at := strings.index(block, "data: ")
			if strings.has_prefix(block, "event: side") || at < 0 {
				continue
			}
			sender_text, _, n_text := strings.partition(block[at + 6:], ":")
			sender, sok := strconv.parse_int(sender_text)
			n, nok := strconv.parse_int(n_text)
			if !sok || !nok || sender < 0 || sender >= LOAD_SENDERS || n != next[sender] {
				testing.expectf(t, false, "client %d: got %q, wanted %v", name, block, next)
				return
			}
			next[sender] += 1
			done += 1
		}
	}
}

@(test)
test_channel_load_with_joins_and_leaves :: proc(t: ^testing.T) {
	app := app_init(Live_T, Live_T{})
	defer app_destroy(&app)
	ch, made := channel_make(&app, Channel_Options{history = LOAD_SENDERS * LOAD_EVENTS, max_bytes = 1 << 20})
	testing.expect(t, made)
	app.state.channel = ch
	get(&app, "/feed", proc(c: ^Ctx(Live_T)) -> Res {
		if !sse_begin(c) {
			return err(500, "sse")
		}
		live, ok := live_open(c, Live_Options{max_waiting_bytes = 4 << 20})
		if ok {
			_ = channel_join(c.app.channel, live, req_header(c, "Last-Event-ID"))
			live_t_publish(c.app, live)
		}
		return streamed()
	})
	get(&app, "/say/:n", proc(c: ^Ctx(Live_T)) -> Res {
		n, _ := strconv.parse_int(param(c, "n") or_else "")
		load_t_send(c.app.channel, LOAD_SENDERS - 1, n)
		return text(200, "ok")
	})
	rs, serr := start(&app, "127.0.0.1", 0, 4)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	load := Load_T{app = &app, port = rs.port}
	clients := new([LOAD_EARLY + LOAD_LATE]Channel_T_Client)
	defer free(clients)
	for i in 0 ..< LOAD_EARLY {
		channel_t_open(t, &app.state, rs.port, &clients[i])
		load.recent[i] = app.state.live
	}
	threads: [LOAD_CHURNERS + LOAD_SENDERS + 1]^thread.Thread
	for i in 0 ..< LOAD_CHURNERS {
		threads[i] = thread.create_and_start_with_poly_data(&load, load_t_churn)
	}
	threads[LOAD_CHURNERS] = thread.create_and_start_with_poly_data(&load, load_t_side)
	for i in 0 ..< LOAD_SENDERS - 1 {
		threads[LOAD_CHURNERS + 1 + i] = thread.create_and_start_with_poly_data2(&load, i, load_t_sender)
	}
	threads[len(threads) - 1] = thread.create_and_start_with_poly_data(&load, load_t_handler_sender)
	// These join while events flow; an id that the history does not have gives all of it.
	for i in LOAD_EARLY ..< LOAD_EARLY + LOAD_LATE {
		time.sleep(3 * time.Millisecond)
		channel_t_open(t, &app.state, rs.port, &clients[i], "start")
	}
	for &cl, i in clients {
		_ = net_set_timeout(&cl.c, 10 * time.Second)
		load_t_check(t, &cl, i)
	}
	sync.atomic_store(&load.stop, 1)
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	for &cl in clients {
		channel_t_close(&cl)
	}
}
