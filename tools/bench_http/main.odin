package main

// HTTP parser and net/http head-read benchmark.
//
// Usage: odin run tools/bench_http -collection:onaz=. -o:speed
// (add -microarch:native to compare against a native-tuned C build).
//
// It measures:
//   1. onaz:net/http/parse request/response parse throughput on small,
//      typical browser and ~20-header CDN heads;
//   2. onaz:net/http read_head cost per response over a loopback server,
//      plus allocations per response head measured under a tracking
//      allocator.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:strings"
import "core:thread"
import "core:time"
import http "onaz:net/http"
import parse "onaz:net/http/parse"

@(private)
bench_sink: u64

SMALL_REQUEST :: "GET / HTTP/1.1\r\nHost: example.com\r\n\r\n"

BROWSER_REQUEST :: "GET /search?q=odin+http+parser&client=firefox-b-d HTTP/1.1\r\n" + \
	"Host: www.example.com\r\n" + \
	"User-Agent: Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:131.0) Gecko/20100101 Firefox/131.0\r\n" + \
	"Accept: text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8\r\n" + \
	"Accept-Language: en-US,en;q=0.5\r\n" + \
	"Accept-Encoding: gzip, deflate, br, zstd\r\n" + \
	"DNT: 1\r\n" + \
	"Connection: keep-alive\r\n" + \
	"Cookie: session=abc123def456; theme=dark\r\n" + \
	"Upgrade-Insecure-Requests: 1\r\n" + \
	"Sec-Fetch-Dest: document\r\n" + \
	"Sec-Fetch-Mode: navigate\r\n" + \
	"Sec-Fetch-Site: cross-site\r\n" + \
	"\r\n"

SMALL_RESPONSE :: "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\n"

BROWSER_RESPONSE :: "HTTP/1.1 200 OK\r\n" + \
	"Date: Tue, 15 Dec 2026 08:00:00 GMT\r\n" + \
	"Server: nginx/1.24.0\r\n" + \
	"Content-Type: text/html; charset=utf-8\r\n" + \
	"Content-Length: 12345\r\n" + \
	"Connection: keep-alive\r\n" + \
	"Cache-Control: max-age=0, private, must-revalidate\r\n" + \
	"Set-Cookie: session=abc; Path=/; HttpOnly; Secure; SameSite=Lax\r\n" + \
	"Vary: Accept-Encoding\r\n" + \
	"X-Content-Type-Options: nosniff\r\n" + \
	"X-Frame-Options: SAMEORIGIN\r\n" + \
	"\r\n"


BROWSER_HEAD_ZERO :: "HTTP/1.1 200 OK\r\n" + \
	"Date: Tue, 15 Dec 2026 08:00:00 GMT\r\n" + \
	"Server: nginx/1.24.0\r\n" + \
	"Content-Type: text/html; charset=utf-8\r\n" + \
	"Content-Length: 0\r\n" + \
	"Connection: keep-alive\r\n" + \
	"Cache-Control: max-age=0, private, must-revalidate\r\n" + \
	"Set-Cookie: session=abc; Path=/; HttpOnly; Secure; SameSite=Lax\r\n" + \
	"Vary: Accept-Encoding\r\n" + \
	"X-Content-Type-Options: nosniff\r\n" + \
	"X-Frame-Options: SAMEORIGIN\r\n" + \
	"\r\n"

CDN_RESPONSE :: "HTTP/1.1 206 Partial Content\r\n" + \
	"Date: Tue, 15 Dec 2026 08:00:00 GMT\r\n" + \
	"Content-Type: application/octet-stream\r\n" + \
	"Content-Length: 1048576\r\n" + \
	"Content-Range: bytes 0-1048575/10485760\r\n" + \
	"Connection: keep-alive\r\n" + \
	"ETag: \"9f86d081884c7d659a2feaa0c55ad015\"\r\n" + \
	"Last-Modified: Mon, 14 Dec 2026 10:20:30 GMT\r\n" + \
	"Server: cloudflare\r\n" + \
	"CF-Ray: 8f3a1b2c3d4e5f60-SJC\r\n" + \
	"CF-Cache-Status: HIT\r\n" + \
	"Cache-Control: public, max-age=31536000, immutable\r\n" + \
	"Expires: Wed, 15 Dec 2027 08:00:00 GMT\r\n" + \
	"Vary: Accept-Encoding\r\n" + \
	"Age: 12345\r\n" + \
	"Strict-Transport-Security: max-age=63072000; includeSubDomains; preload\r\n" + \
	"X-Content-Type-Options: nosniff\r\n" + \
	"Alt-Svc: h3=\":443\"; ma=86400\r\n" + \
	"Accept-Ranges: bytes\r\n" + \
	"Access-Control-Allow-Origin: *\r\n" + \
	"Cross-Origin-Resource-Policy: cross-origin\r\n" + \
	"Via: 1.1 varnish\r\n" + \
	"\r\n"

CDN_HEAD_ZERO :: "HTTP/1.1 206 Partial Content\r\n" + \
	"Date: Tue, 15 Dec 2026 08:00:00 GMT\r\n" + \
	"Content-Type: application/octet-stream\r\n" + \
	"Content-Length: 0\r\n" + \
	"Content-Range: bytes 0-1048575/10485760\r\n" + \
	"Connection: keep-alive\r\n" + \
	"ETag: \"9f86d081884c7d659a2feaa0c55ad015\"\r\n" + \
	"Last-Modified: Mon, 14 Dec 2026 10:20:30 GMT\r\n" + \
	"Server: cloudflare\r\n" + \
	"CF-Ray: 8f3a1b2c3d4e5f60-SJC\r\n" + \
	"CF-Cache-Status: HIT\r\n" + \
	"Cache-Control: public, max-age=31536000, immutable\r\n" + \
	"Expires: Wed, 15 Dec 2027 08:00:00 GMT\r\n" + \
	"Vary: Accept-Encoding\r\n" + \
	"Age: 12345\r\n" + \
	"Strict-Transport-Security: max-age=63072000; includeSubDomains; preload\r\n" + \
	"X-Content-Type-Options: nosniff\r\n" + \
	"Alt-Svc: h3=\":443\"; ma=86400\r\n" + \
	"Accept-Ranges: bytes\r\n" + \
	"Access-Control-Allow-Origin: *\r\n" + \
	"Cross-Origin-Resource-Policy: cross-origin\r\n" + \
	"Via: 1.1 varnish\r\n" + \
	"\r\n"

HEADERS_SMALL :: "Host: example.com\r\n\r\n"

HEADERS_BROWSER :: "Host: www.example.com\r\n" + \
	"User-Agent: Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:131.0) Gecko/20100101 Firefox/131.0\r\n" + \
	"Accept: text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8\r\n" + \
	"Accept-Language: en-US,en;q=0.5\r\n" + \
	"Accept-Encoding: gzip, deflate, br, zstd\r\n" + \
	"DNT: 1\r\n" + \
	"Connection: keep-alive\r\n" + \
	"Cookie: session=abc123def456; theme=dark\r\n" + \
	"Upgrade-Insecure-Requests: 1\r\n" + \
	"Sec-Fetch-Dest: document\r\n" + \
	"Sec-Fetch-Mode: navigate\r\n" + \
	"Sec-Fetch-Site: cross-site\r\n" + \
	"\r\n"

CHUNKED_SMALL :: "b\r\nhello world\r\n0\r\n\r\n"

build_chunked_payload :: proc(chunk_len, chunk_count: int) -> string {
	b := strings.builder_make()
	hex := "0123456789abcdef"
	for _ in 0 ..< chunk_count {
		v := chunk_len
		digits: [16]byte
		n := 0
		for {
			digits[n] = hex[v % 16]
			n += 1
			v /= 16
			if v == 0 {
				break
			}
		}
		for i := n - 1; i >= 0; i -= 1 {
			strings.write_byte(&b, digits[i])
		}
		strings.write_string(&b, "\r\n")
		for _ in 0 ..< chunk_len {
			strings.write_byte(&b, 'A')
		}
		strings.write_string(&b, "\r\n")
	}
	strings.write_string(&b, "0\r\n\r\n")
	return strings.to_string(b)
}

Payload :: struct {
	name: string,
	data: string,
	iters: int,
}

make_payload :: proc(name, data: string) -> Payload {
	iters := 256_000_000 / max(len(data), 1)
	if iters < 20000 {
		iters = 20000
	}
	return Payload{name = name, data = data, iters = iters}
}

bench_parse_request :: proc(p: Payload) -> (ns_op, mb_s: f64) {
	data := transmute([]byte)p.data
	headers: [64]parse.Header
	line: parse.Request_Line
	sink: u64
	for _ in 0 ..< 1000 {
		c, _ := parse.parse_request(data, &line, headers[:])
		sink += u64(c) + u64(len(line.method))
	}
	start := time.tick_now()
	for _ in 0 ..< p.iters {
		c, _ := parse.parse_request(data, &line, headers[:])
		sink += u64(c) + u64(len(line.method)) + u64(line.header_count)
	}
	elapsed := time.tick_since(start)
	bench_sink += sink
	secs := time.duration_seconds(elapsed)
	ns_op = secs * 1e9 / f64(p.iters)
	mb_s = (f64(len(data)) * f64(p.iters) / (1024.0 * 1024.0)) / secs if secs > 0 else 0
	return
}

bench_parse_response :: proc(p: Payload) -> (ns_op, mb_s: f64) {
	data := transmute([]byte)p.data
	headers: [64]parse.Header
	line: parse.Response_Line
	sink: u64
	for _ in 0 ..< 1000 {
		c, _ := parse.parse_response(data, &line, headers[:])
		sink += u64(c) + u64(line.status)
	}
	start := time.tick_now()
	for _ in 0 ..< p.iters {
		c, _ := parse.parse_response(data, &line, headers[:])
		sink += u64(c) + u64(line.status) + u64(line.header_count)
	}
	elapsed := time.tick_since(start)
	bench_sink += sink
	secs := time.duration_seconds(elapsed)
	ns_op = secs * 1e9 / f64(p.iters)
	mb_s = (f64(len(data)) * f64(p.iters) / (1024.0 * 1024.0)) / secs if secs > 0 else 0
	return
}

bench_parse_headers :: proc(p: Payload) -> (ns_op, mb_s: f64) {
	data := transmute([]byte)p.data
	headers: [64]parse.Header
	sink: u64
	for _ in 0 ..< 1000 {
		c, _ := parse.parse_headers(data, headers[:])
		sink += u64(c) + u64(len(headers[0].name))
	}
	start := time.tick_now()
	for _ in 0 ..< p.iters {
		c, _ := parse.parse_headers(data, headers[:])
		sink += u64(c) + u64(len(headers[0].name))
	}
	elapsed := time.tick_since(start)
	bench_sink += sink
	secs := time.duration_seconds(elapsed)
	ns_op = secs * 1e9 / f64(p.iters)
	mb_s = (f64(len(data)) * f64(p.iters) / (1024.0 * 1024.0)) / secs if secs > 0 else 0
	return
}

bench_decode_chunked :: proc(p: Payload) -> (ns_op, mb_s: f64) {
	encoded := transmute([]byte)p.data
	scratch := make([]byte, len(encoded))
	defer delete(scratch)
	sink: u64
	for _ in 0 ..< 1000 {
		copy(scratch, encoded)
		dec: parse.Chunked_Decoder
		d, l, st := parse.decode_chunked(&dec, scratch)
		sink += u64(d) + u64(l) + u64(st)
	}
	start := time.tick_now()
	for _ in 0 ..< p.iters {
		copy(scratch, encoded)
		dec: parse.Chunked_Decoder
		d, l, st := parse.decode_chunked(&dec, scratch)
		sink += u64(d) + u64(l) + u64(st)
	}
	elapsed := time.tick_since(start)
	bench_sink += sink
	secs := time.duration_seconds(elapsed)
	ns_op = secs * 1e9 / f64(p.iters)
	mb_s = (f64(len(encoded)) * f64(p.iters) / (1024.0 * 1024.0)) / secs if secs > 0 else 0
	return
}

run_parse_benchmarks :: proc() {
	fmt.println("== parse throughput ==")
	reqs := []Payload{
		make_payload("request/small", SMALL_REQUEST),
		make_payload("request/browser", BROWSER_REQUEST),
	}
	for p in reqs {
		ns_op, mb_s := bench_parse_request(p)
		fmt.printfln("%-18s %7.2f ns/op  %8.1f MB/s  (%d bytes)", p.name, ns_op, mb_s, len(p.data))
	}
	resps := []Payload{
		make_payload("response/small", SMALL_RESPONSE),
		make_payload("response/browser", BROWSER_RESPONSE),
		make_payload("response/cdn20", CDN_RESPONSE),
	}
	for p in resps {
		ns_op, mb_s := bench_parse_response(p)
		fmt.printfln("%-18s %7.2f ns/op  %8.1f MB/s  (%d bytes)", p.name, ns_op, mb_s, len(p.data))
	}
	headers_cases := []Payload{
		make_payload("headers/small", HEADERS_SMALL),
		make_payload("headers/browser", HEADERS_BROWSER),
	}
	for p in headers_cases {
		ns_op, mb_s := bench_parse_headers(p)
		fmt.printfln("%-18s %7.2f ns/op  %8.1f MB/s  (%d bytes)", p.name, ns_op, mb_s, len(p.data))
	}
	chunk_multi := build_chunked_payload(64, 64)
	defer delete(chunk_multi)
	chunked_cases := []Payload{
		make_payload("chunked/small", CHUNKED_SMALL),
		make_payload("chunked/multi", chunk_multi),
	}
	for p in chunked_cases {
		ns_op, mb_s := bench_decode_chunked(p)
		fmt.printfln("%-18s %7.2f ns/op  %8.1f MB/s  (%d bytes)", p.name, ns_op, mb_s, len(p.data))
	}
}

Head_Server :: struct {
	listen:   net.TCP_Socket,
	response: string,
	count:    int,
	failed:   bool,
}

send_all_tcp :: proc(sock: net.TCP_Socket, data: []byte) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != nil || n <= 0 {
			return false
		}
		sent += n
	}
	return true
}

head_server_thread :: proc(data: rawptr) {
	server := (^Head_Server)(data)
	client, _, aerr := net.accept_tcp(server.listen)
	if aerr != nil {
		server.failed = true
		return
	}
	defer net.close(client)
	body := transmute([]byte)server.response
	for _ in 0 ..< server.count {
		if !send_all_tcp(client, body) {
			server.failed = true
			return
		}
	}
}

start_head_server :: proc(response: string, count: int) -> (server: ^Head_Server, base_url: string, th: ^thread.Thread) {
	server = new(Head_Server)
	server.response = response
	server.count = count
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	if lerr != nil {
		fmt.eprintln("listen failed:", lerr)
		return
	}
	server.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	if eperr != nil {
		fmt.eprintln("bound_endpoint failed:", eperr)
		return
	}
	th = thread.create_and_start_with_data(rawptr(server), head_server_thread)
	b := strings.builder_make()
	strings.write_string(&b, "http://127.0.0.1:")
	http_write_u64(&b, u64(ep.port))
	base_url = strings.to_string(b)
	return
}

stop_head_server :: proc(server: ^Head_Server, th: ^thread.Thread, url: string) {
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	delete(url, context.allocator)
	free(server)
}

http_write_u64 :: proc(b: ^strings.Builder, value: u64) {
	digits: [20]byte
	n := 0
	v := value
	for {
		digits[n] = byte('0' + v % 10)
		n += 1
		v /= 10
		if v == 0 {
			break
		}
	}
	for i := n - 1; i >= 0; i -= 1 {
		strings.write_byte(b, digits[i])
	}
}

measure_head_read :: proc(name, response: string, count: int, allocator: runtime.Allocator) {
	server, base_url, th := start_head_server(response, count)
	defer stop_head_server(server, th, base_url)
	conn := new(http.Conn)
	defer {
		http.close(conn)
		free(conn)
	}
	if err := http.dial(conn, base_url, allocator); err != nil {
		fmt.eprintln("dial failed:", err)
		return
	}
	start := time.tick_now()
	for _ in 0 ..< count {
		resp, err := http.read_head(conn, allocator)
		if err != nil {
			fmt.eprintln("read_head failed:", err, "at", name)
			return
		}
		http.free_response(resp, allocator)
	}
	elapsed := time.tick_since(start)
	ns_resp := f64(elapsed) / f64(count)
	fmt.printfln("%-18s %8.1f ns/response  %8.2f us total  (%d responses)", name, ns_resp, f64(elapsed) / 1000.0, count)
}

measure_head_allocations :: proc(name, response: string) -> int {
	server, base_url, th := start_head_server(response, 1)
	defer stop_head_server(server, th, base_url)
	conn := new(http.Conn)
	defer {
		http.close(conn)
		free(conn)
	}
	if err := http.dial(conn, base_url); err != nil {
		fmt.eprintln("alloc dial failed:", err)
		return -1
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	before := track.total_allocation_count
	resp, err := http.read_head(conn, mem.tracking_allocator(&track))
	if err != nil {
		fmt.eprintln("alloc read_head failed:", err)
		return -1
	}
	after := track.total_allocation_count
	http.free_response(resp, mem.tracking_allocator(&track))
	return int(after - before)
}

run_head_benchmarks :: proc() {
	fmt.println("== net/http read_head (loopback) ==")
	RESPONSES :: 2000
	measure_head_read("head/browser", BROWSER_HEAD_ZERO, RESPONSES, context.allocator)
	measure_head_read("head/cdn20", CDN_HEAD_ZERO, RESPONSES, context.allocator)
	allocs_browser := measure_head_allocations("browser", BROWSER_HEAD_ZERO)
	allocs_cdn := measure_head_allocations("cdn20", CDN_HEAD_ZERO)
	fmt.printfln("allocations/head  browser=%d  cdn20=%d", allocs_browser, allocs_cdn)
}

main :: proc() {
	run_parse_benchmarks()
	run_head_benchmarks()
	// Keep the measured payload observable across frames.
	fmt.printfln("sink=%d", bench_sink)
}
