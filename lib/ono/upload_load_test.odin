package ono

import "core:log"
import "core:net"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:net/loop"

@(private = "file")
UPLOAD_LOAD_TEST :: #config(ONO_UPLOAD_LOAD, false)

@(private = "file")
Upload_Load_State :: struct {
	bytes: u64,
	begun: sync.Sema,
}

@(private = "file")
Upload_Load_Client :: struct {
	client: ^Socket_Client,
	ready: ^sync.Sema,
	go:    ^sync.Sema,
	ok:    bool,
}

@(private = "file")
upload_load_client :: proc(data: rawptr) {
	job := cast(^Upload_Load_Client)data
	client := job.client
	sync.sema_post(job.ready)
	sync.sema_wait(job.go)
	block: [64 * 1024]u8
	for _ in 0 ..< 800 {
		if !client_send_str(client, string(block[:])) {
			return
		}
	}
	body: [64]u8
	status, _, read_ok := wire_read_answer(client, body[:])
	job.ok = read_ok && status == 200
}

// upload_load_prepare warms connections and waits until all upload heads have landed.
@(private = "file")
upload_load_prepare :: proc(t: ^testing.T, rs: ^Running_Server(Upload_Load_State), app: ^App(Upload_Load_State), clients: []Socket_Client) -> (int, int, bool) {
	for &client in clients {
		connected: bool
		client, connected = client_dial(rs.port)
		if !testing.expect(t, connected) {
			return 0, 0, false
		}
		if !testing.expect(t, net.set_option(client.sock, .Receive_Timeout, 30 * time.Second) == nil) {
			return 0, 0, false
		}
		if !testing.expect(t, client_send_str(&client, "GET /warm HTTP/1.1\r\nHost: x\r\n\r\n")) {
			return 0, 0, false
		}
		body: [16]u8
		status, _, ok := wire_read_answer(&client, body[:])
		if !testing.expect(t, ok && status == 200) {
			return 0, 0, false
		}
	}
	idle := upload_load_memory_kib("VmRSS:")
	for &client in clients {
		if !testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 52428800\r\n\r\n")) {
			return 0, 0, false
		}
	}
	for _ in clients {
		if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.begun, 5 * time.Second)) {
			return 0, 0, false
		}
	}
	barrier: sync.Sema
	// The wait below keeps barrier alive until the posted callback has completed.
	if !testing.expect_value(t, loop.loop_defer(&rs.workers[0].server.lp, proc(l: ^loop.Loop, p: rawptr) {
		_ = l
		sync.sema_post(cast(^sync.Sema)p)
	}, cast(rawptr)&barrier), .None) {
		return 0, 0, false
	}
	sync.sema_wait(&barrier)
	waiting := upload_load_memory_kib("VmRSS:")
	return idle, waiting, true
}

@(test)
test_upload_twenty_50mb :: proc(t: ^testing.T) {
	if !UPLOAD_LOAD_TEST {
		return
	}
	app := app_init(Upload_Load_State, Upload_Load_State{}, App_Options{max_body_bytes = 60 * 1024 * 1024})
	defer app_destroy(&app)
	callbacks := Upload(Upload_Load_State){
		begin = proc(c: ^Ctx(Upload_Load_State)) -> Res {
			sync.sema_post(&c.app.begun)
			return nil
		},
		piece = proc(c: ^Ctx(Upload_Load_State), data: []u8) -> Res {
			c.app.bytes += u64(len(data))
			return nil
		},
		end = proc(c: ^Ctx(Upload_Load_State)) -> Res {
			_ = c
			return text(200, "ok")
		},
	}
	if !testing.expect(t, post_upload(&app, "/upload", callbacks)) {
		return
	}
	get(&app, "/warm", proc(c: ^Ctx(Upload_Load_State)) -> Res {
		_ = c
		return text(200, "ok")
	})
	clients: [20]Socket_Client
	defer for &client in clients {
		client_close(&client)
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	cold := upload_load_memory_kib("VmRSS:")
	idle, waiting, prepared := upload_load_prepare(t, &rs, &app, clients[:])
	if !prepared {
		return
	}
	ready, go: sync.Sema
	jobs: [20]Upload_Load_Client
	threads: [20]^thread.Thread
	for i in 0 ..< len(jobs) {
		jobs[i] = Upload_Load_Client{client = &clients[i], ready = &ready, go = &go}
		threads[i] = thread.create_and_start_with_data(&jobs[i], upload_load_client)
		if threads[i] == nil {
			sync.sema_post(&ready)
		}
	}
	for _ in jobs {
		sync.sema_wait(&ready)
	}
	for _ in jobs {
		sync.sema_post(&go)
	}
	for i in 0 ..< len(jobs) {
		if threads[i] != nil {
			thread.join(threads[i])
			thread.destroy(threads[i])
		}
		testing.expect(t, jobs[i].ok)
	}
	stop(&rs)
	testing.expect_value(t, app.state.bytes, u64(20 * 50 * 1024 * 1024))
	log.infof("20 uploads: cold %d KiB, idle %d KiB, waiting %d KiB, peak %d KiB", cold, idle, waiting, upload_load_memory_kib("VmHWM:"))
	log.infof("RSS delta per connection %d bytes; per waiting upload %d bytes", (idle - cold) * 1024 / 20, (waiting - idle) * 1024 / 20)
}
