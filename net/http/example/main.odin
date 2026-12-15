package main

// Standalone example for onaz:net/http that needs no external network:
// a loopback server thread answers one request on 127.0.0.1.
// Run from the collection root:
//   odin run net/http/example -collection:onaz=.

import "core:fmt"
import "core:net"
import "core:thread"
import "onaz:net/http"

RESPONSE :: "HTTP/1.1 200 OK\r\n" + \
	"Content-Type: text/plain\r\n" + \
	"Content-Length: 11\r\n" + \
	"Connection: keep-alive\r\n" + \
	"\r\n" + \
	"hello world"

Server :: struct {
	listen: net.TCP_Socket,
	failed: bool,
}

server_thread :: proc(data: rawptr) {
	server := (^Server)(data)
	client, _, aerr := net.accept_tcp(server.listen)
	if aerr != nil {
		server.failed = true
		return
	}
	defer net.close(client)
	request: [1024]byte
	_, _ = net.recv_tcp(client, request[:])
	payload := transmute([]byte)string(RESPONSE)
	sent := 0
	for sent < len(payload) {
		n, serr := net.send_tcp(client, payload[sent:])
		if serr != nil || n <= 0 {
			server.failed = true
			return
		}
		sent += n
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
		thread.join(th)
		thread.destroy(th)
		net.close(server.listen)
	}
	url := fmt.tprintf("http://127.0.0.1:%d/hello", ep.port)
	conn: http.Conn
	defer http.close(&conn)
	if derr := http.dial(&conn, url); derr != nil {
		fmt.eprintln("dial failed:", derr)
		return
	}
	if serr := http.send(&conn, http.Request{method = .GET, url = url}); serr != nil {
		fmt.eprintln("send failed:", serr)
		return
	}
	resp, herr := http.read_head(&conn)
	if herr != nil {
		fmt.eprintln("read_head failed:", herr)
		return
	}
	defer http.free_response(resp)
	fmt.printfln("status=%d reason=%q content_length=%v headers=%d",
		resp.status, resp.reason, resp.content_length, len(resp.headers))
	buf: [64]u8
	total := 0
	for {
		n, done, berr := http.read_body(&conn, buf[:])
		if berr != nil {
			fmt.eprintln("read_body failed:", berr)
			return
		}
		total += n
		if done {
			break
		}
	}
	fmt.printfln("body bytes received: %d", total)
}
