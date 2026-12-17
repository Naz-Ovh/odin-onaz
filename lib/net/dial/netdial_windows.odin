#+build windows
package dial

// Per-OS connect primitives for Windows (see netdial.odin for the
// contract): a non-blocking connect started by dial_begin, waited
// on with select(2) by dial_wait_any, and given its SO_ERROR
// verdict by dial_finish.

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

timeout_timeval :: proc "contextless" (timeout: time.Duration) -> windows.timeval {
	budget := timeout
	if budget < 0 {
		budget = 0
	}
	secs := i64(budget / time.Second)
	usecs := i64((budget % time.Second) / time.Microsecond)
	return windows.timeval{tv_sec = windows.c_long(secs), tv_usec = windows.c_long(usecs)}
}

finalize_socket :: proc(tcp: net.TCP_Socket) -> Dial_Error {
	if berr := net.set_blocking(tcp, true); berr != nil {
		return .Io
	}
	if nerr := net.set_option(tcp, .TCP_Nodelay, true); nerr != nil {
		return .Io
	}
	return .None
}

@(require_results)
dial_begin :: proc(endpoint: net.Endpoint) -> (socket: net.TCP_Socket, pending: bool, err: Dial_Error) {
	if !endpoint_valid(endpoint) {
		return {}, false, .Invalid
	}
	sock_any, cerr := net.create_socket(net.family_from_endpoint(endpoint), .TCP)
	if cerr != nil {
		return {}, false, .Io
	}
	tcp := sock_any.(net.TCP_Socket)
	_ = net.set_option(tcp, .Reuse_Address, true)
	sock := windows.SOCKET(tcp)
	if berr := net.set_blocking(tcp, false); berr != nil {
		net.close(tcp)
		return {}, false, .Io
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
		return {}, false, .Invalid
	}
	res := windows.connect(sock, &storage, windows.c_int(addr_len))
	if res == 0 {
		if ferr := finalize_socket(tcp); ferr != .None {
			net.close(tcp)
			return {}, false, ferr
		}
		return tcp, false, .None
	}
	code := windows.WSAGetLastError()
	if code != windows.WSAEWOULDBLOCK {
		net.close(tcp)
		return {}, false, dial_wsa_error(code)
	}
	return tcp, true, .None
}

@(require_results)
dial_wait_any :: proc(socks: []net.TCP_Socket, timeout: time.Duration) -> (index: int, ready: bool, err: Dial_Error) {
	n := min(len(socks), MAX_RACE_ENDPOINTS)
	if n == 0 {
		return -1, false, .None
	}
	writefds := windows.fd_set{fd_count = windows.c_uint(n)}
	for i in 0 ..< n {
		writefds.fd_array[i] = windows.SOCKET(socks[i])
	}
	tv := timeout_timeval(timeout)
	sel := windows.select(0, nil, &writefds, nil, &tv)
	if sel == windows.SOCKET_ERROR {
		return -1, false, dial_wsa_error(windows.WSAGetLastError())
	}
	if sel == 0 {
		return -1, false, .None
	}
	for j in 0 ..< n {
		target := windows.SOCKET(socks[j])
		for k in 0 ..< int(writefds.fd_count) {
			if writefds.fd_array[k] == target {
				return j, true, .None
			}
		}
	}
	return -1, false, .None
}

@(require_results)
dial_finish :: proc(socket: net.TCP_Socket) -> Dial_Error {
	sock := windows.SOCKET(socket)
	so_err: windows.c_int
	so_len: windows.c_int = size_of(so_err)
	gres := windows.getsockopt(sock, windows.SOL_SOCKET, windows.SO_ERROR, cast([^]c.char)(&so_err), &so_len)
	if gres == windows.SOCKET_ERROR {
		return dial_wsa_error(windows.WSAGetLastError())
	}
	if so_err != 0 {
		return dial_wsa_error(so_err)
	}
	return finalize_socket(socket)
}
