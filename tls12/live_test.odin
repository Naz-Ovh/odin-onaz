package tls12

import "core:net"
import "core:testing"

TLS12_LIVE_TESTS :: #config(TLS12_LIVE_TESTS, false)

live_handshake :: proc(host: string, port: int) -> (Socket, Error) {
	sock: Socket
	tcp, derr := net.dial_tcp_from_hostname_with_port_override(host, port)
	if derr != nil {
		return sock, Protocol_Error.Handshake_Failure
	}
	err := client_handshake(&sock, tcp, host, nil, context.allocator)
	return sock, err
}

@(test)
test_live_tls12_only_host :: proc(t: ^testing.T) {
	when !TLS12_LIVE_TESTS {
		return
	}
	sock, err := live_handshake("tls-v1-2.badssl.com", 1012)
	if !testing.expect(t, err == nil, "live TLS 1.2 handshake failed") {
		close(&sock)
		return
	}
	defer close(&sock)
	req := "GET / HTTP/1.1\r\nHost: tls-v1-2.badssl.com\r\nConnection: close\r\n\r\n"
	_, serr := send(&sock, transmute([]byte)req)
	testing.expect(t, serr == nil, "live send failed")
	buf: [4096]byte
	n, rerr := recv(&sock, buf[:])
	testing.expect(t, rerr == nil || n > 0, "live recv failed")
	testing.expect(t, n >= 5 && string(buf[:5]) == "HTTP/", "live response not HTTP")
}

@(test)
test_live_expired_rejected :: proc(t: ^testing.T) {
	when !TLS12_LIVE_TESTS {
		return
	}
	sock, err := live_handshake("expired.badssl.com", 443)
	defer close(&sock)
	testing.expect(t, err != nil, "expired certificate must be rejected")
	if err == nil {
		testing.expect(t, false, "expired handshake unexpectedly succeeded")
	}
}

@(test)
test_live_wrong_host_rejected :: proc(t: ^testing.T) {
	when !TLS12_LIVE_TESTS {
		return
	}
	sock, err := live_handshake("wrong.host.badssl.com", 443)
	defer close(&sock)
	testing.expect(t, err != nil, "wrong-host certificate must be rejected")
	if err == nil {
		testing.expect(t, false, "wrong-host handshake unexpectedly succeeded")
	}
}