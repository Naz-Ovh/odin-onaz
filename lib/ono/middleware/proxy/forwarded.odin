package proxy

import "base:runtime"
import "core:mem"
import "core:net"
import "core:strings"
import server "onaz:net/http/server"

// peer_addr_text formats a peer address into buf.
peer_addr_text :: proc(buf: []u8, addr: net.Address, arena: mem.Allocator) -> string {
	b := strings.Builder{}
	(^runtime.Raw_Dynamic_Array)(&b.buf)^ = runtime.Raw_Dynamic_Array{
		data      = rawptr(&buf[0]),
		len       = 0,
		cap       = len(buf),
		allocator = arena,
	}
	return net.address_to_string_builder(addr, &b)
}

// peer_info returns the peer text of the client connection and whether its peer is a trusted
// proxy. The text lives in the request, because the target may read it only when a connection is free.
peer_info :: proc(pr: ^Req, r: ^Request) -> (peer_text: string, trusted: bool) {
	addr, unix, perr := server.response_peer_address(r.raw_resp)
	if perr != .None {
		return "", false
	}
	if r._env != nil {
		trusted = r._env.unix_trusted if unix else is_trusted(r._env, addr)
	}
	if unix || addr == nil {
		return "", trusted
	}
	return peer_addr_text(pr.peer_buf[:], addr, r.arena), trusted
}

// make_forwarded builds the three X-Forwarded-* headers in out and returns their count.
// The trusted client's own values are gathered in one walk over the request headers.
make_forwarded :: proc(
	pr: ^Req,
	r: ^Request,
	client_host: string,
	conn: ^Conn_Names,
	out: ^[3]Header_Pair,
) -> (count: int, ok: bool) {
	arena := r.arena
	peer_text, trusted := peer_info(pr, r)
	// Gather the client's X-Forwarded-* values in one walk, each only when kept.
	have_for := false
	for_len := 0
	proto_found := ""
	host_found := ""
	if trusted {
		want_for := !conn_has(conn, "X-Forwarded-For")
		want_proto := !conn_has(conn, "X-Forwarded-Proto")
		want_host := !conn_has(conn, "X-Forwarded-Host")
		if want_for || want_proto || want_host {
			for h in r.req_headers {
				if len(h.value) == 0 {
					continue
				}
				switch len(h.name) {
				case 15:
					if want_for && eq_ci_ascii(h.name, "X-Forwarded-For") {
						if have_for {
							for_len += 2
						}
						for_len += len(h.value)
						have_for = true
					}
				case 16:
					if want_host && len(host_found) == 0 && eq_ci_ascii(h.name, "X-Forwarded-Host") {
						host_found = h.value
					}
				case 17:
					if want_proto && len(proto_found) == 0 && eq_ci_ascii(h.name, "X-Forwarded-Proto") {
						proto_found = h.value
					}
				}
			}
		}
	}
	// X-Forwarded-For.
	need := for_len
	if len(peer_text) > 0 {
		if have_for {
			need += 2
		}
		need += len(peer_text)
	}
	if need > 0 {
		if !have_for {
			out[count] = Header_Pair{name = "X-Forwarded-For", value = peer_text}
			count += 1
		} else {
			buf, err := make([]u8, need, arena)
			if err != nil {
				return 0, false
			}
			off := 0
			first := true
			for h in r.req_headers {
				if len(h.name) != 15 || len(h.value) == 0 || !eq_ci_ascii(h.name, "X-Forwarded-For") {
					continue
				}
				if !first {
					off += copy(buf[off:], ", ")
				}
				off += copy(buf[off:], transmute([]u8)h.value)
				first = false
			}
			if len(peer_text) > 0 {
				if !first {
					off += copy(buf[off:], ", ")
				}
				off += copy(buf[off:], transmute([]u8)peer_text)
			}
			out[count] = Header_Pair{name = "X-Forwarded-For", value = string(buf[:off])}
			count += 1
		}
	}
	// X-Forwarded-Proto.
	proto := proto_found if len(proto_found) > 0 else "http"
	if len(proto) > 0 && value_works(proto) {
		out[count] = Header_Pair{name = "X-Forwarded-Proto", value = proto}
		count += 1
	}
	// X-Forwarded-Host.
	host := host_found if len(host_found) > 0 else client_host
	if len(host) > 0 && value_works(host) {
		out[count] = Header_Pair{name = "X-Forwarded-Host", value = host}
		count += 1
	}
	return count, true
}
