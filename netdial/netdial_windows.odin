#+build windows
package netdial

// Timed TCP connect for Windows: a non-blocking connect waited on
// with select(2) until the deadline, then the SO_ERROR verdict.

import "core:c"
import "core:net"
import "core:sys/windows"
import "core:time"

dial_wsa_error :: proc "contextless" (code: windows.c_int) -> Dial_Error {
	switch code {
	case windows.WSAETIMEDOUT:
		return .Timed_Out
	case windows.WSAECONNREFUSED:
		return .Refused
	case windows.WSAEHOSTUNREACH:
		return .Unreachable
	case windows.WSAENETUNREACH, windows.WSAENETDOWN:
		return .Unreachable
	case:
		return .Io
	}
}

@(require_results)
dial_tcp_timed :: proc(endpoint: net.Endpoint, timeout: time.Duration) -> (socket: net.TCP_Socket, err: Dial_Error) {
	if !endpoint_valid(endpoint) {
		return {}, .Invalid
	}
	sock_any, cerr := net.create_socket(net.family_from_endpoint(endpoint), .TCP)
	if cerr != nil {
		return {}, .Io
	}
	tcp := sock_any.(net.TCP_Socket)
	_ = net.set_option(tcp, .Reuse_Address, true)
	sock := windows.SOCKET(tcp)
	if berr := net.set_blocking(tcp, false); berr != nil {
		net.close(tcp)
		return {}, .Io
	}
	storage: windows.SOCKADDR_STORAGE_LH
	addr_len: int
	switch address in endpoint.address {
	case net.IP4_Address:
		(^windows.sockaddr_in)(&storage)^ = windows.sockaddr_in{
			sin_port = u16be(windows.USHORT(endpoint.port)),
			sin_addr = transmute(windows.in_addr)address,
			sin_family = u16(windows.AF_INET),
		}
		addr_len = size_of(windows.sockaddr_in)
	case net.IP6_Address:
		(^windows.sockaddr_in6)(&storage)^ = windows.sockaddr_in6{
			sin6_port = u16be(windows.USHORT(endpoint.port)),
			sin6_addr = transmute(windows.in6_addr)address,
			sin6_family = u16(windows.AF_INET6),
		}
		addr_len = size_of(windows.sockaddr_in6)
	case:
		net.close(tcp)
		return {}, .Invalid
	}
	connected := false
	res := windows.connect(sock, &storage, windows.c_int(addr_len))
	if res == 0 {
		connected = true
	} else {
		code := windows.WSAGetLastError()
		if code != windows.WSAEWOULDBLOCK {
			net.close(tcp)
			return {}, dial_wsa_error(code)
		}
	}
	if !connected {
		writefds := windows.fd_set{fd_count = 1}
		writefds.fd_array[0] = sock
		secs := i64(timeout / time.Second)
		usecs := i64((timeout % time.Second) / time.Microsecond)
		if secs < 0 {
			secs = 0
			usecs = 0
		}
		tv := windows.timeval{tv_sec = windows.c_long(secs), tv_usec = windows.c_long(usecs)}
		sel := windows.select(0, nil, &writefds, nil, &tv)
		if sel == windows.SOCKET_ERROR {
			net.close(tcp)
			return {}, dial_wsa_error(windows.WSAGetLastError())
		}
		if sel == 0 {
			net.close(tcp)
			return {}, .Timed_Out
		}
		so_err: windows.c_int
		so_len: windows.c_int = size_of(so_err)
		gres := windows.getsockopt(sock, windows.SOL_SOCKET, windows.SO_ERROR, cast([^]c.char)(&so_err), &so_len)
		if gres == windows.SOCKET_ERROR {
			net.close(tcp)
			return {}, dial_wsa_error(windows.WSAGetLastError())
		}
		if so_err != 0 {
			net.close(tcp)
			return {}, dial_wsa_error(so_err)
		}
	}
	if berr := net.set_blocking(tcp, true); berr != nil {
		net.close(tcp)
		return {}, .Io
	}
	if nerr := net.set_option(tcp, .TCP_Nodelay, true); nerr != nil {
		net.close(tcp)
		return {}, .Io
	}
	return tcp, .None
}
