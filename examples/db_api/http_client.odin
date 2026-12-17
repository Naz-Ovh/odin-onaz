// Minimal keep-alive HTTP/1.1 client over core:net + onaz:net/http/parse.
package main

import "core:fmt"
import "core:net"
import "onaz:net/http/parse"

Mini_HTTP_Client :: struct {
	sock:   net.TCP_Socket,
	open:   bool,
	rx:     [32768]u8,
	rx_len: int,
}

mini_http_dial :: proc(c: ^Mini_HTTP_Client, port: int) -> bool {
	c^ = {}
	sock, err := net.dial_tcp_from_endpoint(net.Endpoint{address = net.IP4_Loopback, port = port})
	if err != nil {
		return false
	}
	c.sock = sock
	c.open = true
	return true
}

mini_http_close :: proc(c: ^Mini_HTTP_Client) {
	if c.open {
		net.close(c.sock)
		c.open = false
	}
	c.rx_len = 0
}

mini_http_exchange :: proc(c: ^Mini_HTTP_Client, method, path: string, body: []u8, out: []u8) -> (status: u16, n: int, ok: bool) {
	if !c.open {
		return 0, 0, false
	}
	req_buf: [1024]u8
	req_hdr := ""
	if len(body) > 0 {
		req_hdr = fmt.bprintf(
			req_buf[:],
			"%s %s HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: keep-alive\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n",
			method, path, len(body),
		)
	} else {
		req_hdr = fmt.bprintf(
			req_buf[:],
			"%s %s HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: keep-alive\r\n\r\n",
			method, path,
		)
	}
	if !pg_send_all(c.sock, transmute([]u8)req_hdr) {
		mini_http_close(c)
		return 0, 0, false
	}
	if len(body) > 0 && !pg_send_all(c.sock, body) {
		mini_http_close(c)
		return 0, 0, false
	}
	hdrs: [32]parse.Header
	rline: parse.Response_Line
	consumed := 0
	prev := 0
	for {
		if c.rx_len > 0 {
			cs, st := parse.parse_response(c.rx[:c.rx_len], &rline, hdrs[:], prev)
			if st == .Complete {
				consumed = cs
				break
			}
			if st != .Incomplete {
				mini_http_close(c)
				return 0, 0, false
			}
			prev = c.rx_len
		}
		if c.rx_len >= len(c.rx) {
			mini_http_close(c)
			return 0, 0, false
		}
		got, rerr := net.recv_tcp(c.sock, c.rx[c.rx_len:])
		if rerr != nil || got <= 0 {
			mini_http_close(c)
			return 0, 0, false
		}
		c.rx_len += got
	}
	cl_val, cl_ok := parse.parse_content_length(hdrs[:rline.header_count])
	need := 0
	if cl_ok {
		if v, has := cl_val.(u64); has {
			need = int(v)
		}
	}
	if need > len(out) {
		mini_http_close(c)
		return 0, 0, false
	}
	for c.rx_len - consumed < need {
		if consumed > 0 {
			rem := c.rx_len - consumed
			if rem > 0 {
				copy(c.rx[:rem], c.rx[consumed:c.rx_len])
			}
			c.rx_len = rem
			consumed = 0
		}
		if c.rx_len >= len(c.rx) {
			mini_http_close(c)
			return 0, 0, false
		}
		got, rerr := net.recv_tcp(c.sock, c.rx[c.rx_len:])
		if rerr != nil || got <= 0 {
			mini_http_close(c)
			return 0, 0, false
		}
		c.rx_len += got
	}
	if need > 0 {
		copy(out[:need], c.rx[consumed:consumed + need])
	}
	after := consumed + need
	rem := c.rx_len - after
	if rem > 0 {
		copy(c.rx[:rem], c.rx[after:c.rx_len])
	}
	c.rx_len = rem
	return rline.status, need, true
}
