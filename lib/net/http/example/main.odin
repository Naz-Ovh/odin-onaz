package main

// Standalone example for onaz:net/http that needs no external network: a
// loopback thread serves canned responses on 127.0.0.1 for the high-level
// get/post_json/request calls and then the same request through the low-level
// Conn/dial/send/read_head/read_body building blocks.
// Run from the repository root:
//   odin run lib/net/http/example -collection:onaz=lib

import "core:fmt"
import "core:net"
import "core:strings"
import "core:sync"
import "core:thread"
import "onaz:net/http"

RESPONSE :: "HTTP/1.1 200 OK\r\n" + \
	"Content-Type: text/plain\r\n" + \
	"Content-Length: 11\r\n" + \
	"Connection: close\r\n" + \
	"\r\n" + \
	"hello world"

Server :: struct {
	listen: net.TCP_Socket,
	mu:     sync.Mutex,
	stop:   bool,
	failed: bool,
}

request_content_length :: proc(head: string) -> int {
	start := 0
	for start <= len(head) {
		rel := strings.index(head[start:], "\r\n")
		line_end := len(head)
		if rel >= 0 {
			line_end = start + rel
		}
		line := head[start:line_end]
		if strings.has_prefix(line, "Content-Length:") {
			value := 0
			text := strings.trim_space(line[15:])
			for i in 0 ..< len(text) {
				if text[i] < '0' || text[i] > '9' {
					return 0
				}
				value = value * 10 + int(text[i] - '0')
				if value > 65536 {
					return 0
				}
			}
			return value
		}
		if rel < 0 {
			break
		}
		start = line_end + 2
	}
	return 0
}

serve_client :: proc(server: ^Server, client: net.TCP_Socket) {
	buf: [4096]byte
	have := 0
	need := 0
	for {
		n, rerr := net.recv_tcp(client, buf[have:])
		if rerr != nil || n <= 0 {
			return
		}
		have += n
		if head_end := strings.index(string(buf[:have]), "\r\n\r\n"); head_end >= 0 {
			need = head_end + 4 + request_content_length(string(buf[:head_end]))
			break
		}
		if have >= len(buf) {
			return
		}
	}
	for have < need {
		n, rerr := net.recv_tcp(client, buf[have:need])
		if rerr != nil || n <= 0 {
			return
		}
		have += n
	}
	payload := transmute([]byte)string(RESPONSE)
	sent := 0
	for sent < len(payload) {
		n, serr := net.send_tcp(client, payload[sent:])
		if serr != nil || n <= 0 {
			sync.mutex_lock(&server.mu)
			server.failed = true
			sync.mutex_unlock(&server.mu)
			return
		}
		sent += n
	}
}

server_thread :: proc(data: rawptr) {
	server := (^Server)(data)
	for {
		client, _, aerr := net.accept_tcp(server.listen)
		if aerr != nil {
			return
		}
		sync.mutex_lock(&server.mu)
		stopped := server.stop
		sync.mutex_unlock(&server.mu)
		if stopped {
			net.close(client)
			return
		}
		serve_client(server, client)
		net.close(client)
	}
}

main :: proc() {
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	if lerr != nil {
		fmt.eprintln("listen failed:", lerr)
		return
	}
	server := Server{listen = listen}
	ep, eperr := net.bound_endpoint(listen)
	if eperr != nil {
		fmt.eprintln("bound_endpoint failed:", eperr)
		net.close(listen)
		return
	}
	th := thread.create_and_start_with_data(rawptr(&server), server_thread)
	defer {
		sync.mutex_lock(&server.mu)
		server.stop = true
		sync.mutex_unlock(&server.mu)
		dummy, derr := net.dial_tcp_from_endpoint(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = ep.port})
		if derr == nil {
			net.close(dummy)
		}
		thread.join(th)
		thread.destroy(th)
		net.close(server.listen)
	}
	base := fmt.tprintf("http://127.0.0.1:%d", ep.port)

	// High-level one-liner: body for a 2xx, owned with the allocator.
	body, gerr := http.get(fmt.tprintf("%s/hello", base))
	if gerr != nil {
		fmt.eprintln("get failed:", gerr)
	} else {
		fmt.printfln("get -> %s", body)
		delete(body, context.allocator)
	}

	// High-level JSON POST.
	reply, perr := http.post_json(fmt.tprintf("%s/echo", base), "{\"hello\":\"world\"}")
	if perr != nil {
		fmt.eprintln("post_json failed:", perr)
	} else {
		fmt.printfln("post_json -> status body bytes=%d", len(reply))
		delete(reply, context.allocator)
	}

	// Full result: any status, headers, streaming body and final URL.
	res, rerr := http.request(.GET, fmt.tprintf("%s/info", base))
	if rerr != nil {
		fmt.eprintln("request failed:", rerr)
	} else {
		body_bytes := 0
		head: [11]u8
		head_len := 0
		for chunk in http.body_next(&res) {
			body_bytes += len(chunk)
			for b in chunk {
				if head_len < len(head) {
					head[head_len] = b
					head_len += 1
				}
			}
		}
		if res.body.err != nil {
			fmt.eprintln("body failed:", res.body.err)
		} else {
			fmt.printfln("request -> status=%d headers=%d body=%s body_bytes=%d final_url=%s",
				res.status, len(res.headers), string(head[:head_len]), body_bytes, res.final_url)
		}
		http.result_destroy(&res)
	}

	// Same request through the low-level connection tier.
	low_url := fmt.tprintf("%s/low", base)
	conn: http.Conn
	if derr := http.dial(&conn, low_url, context.allocator); derr != nil {
		fmt.eprintln("dial failed:", derr)
		return
	}
	defer http.close(&conn)
	if serr := http.send(&conn, http.Request{method = .GET, url = low_url}); serr != nil {
		fmt.eprintln("send failed:", serr)
		return
	}
	low_resp, herr := http.read_head(&conn, context.allocator)
	if herr != nil {
		fmt.eprintln("read_head failed:", herr)
		return
	}
	defer http.free_response(low_resp, context.allocator)
	low_body: [64]byte
	total := 0
	for {
		n, done, berr := http.read_body(&conn, low_body[:])
		if berr != nil {
			fmt.eprintln("read_body failed:", berr)
			return
		}
		total += n
		if done {
			break
		}
	}
	fmt.printfln("low-level -> status=%d headers=%d body_bytes=%d", low_resp.status, len(low_resp.headers), total)
}
