#+build windows
#+private package
package loop

import win "core:sys/windows"

// The other NT and Winsock entry points are provided by core:sys/windows.
foreign import ntdll "system:ntdll.lib"

@(default_calling_convention = "system")
foreign ntdll {
	NtCancelIoFileEx :: proc(
		file: win.HANDLE,
		request: ^win.IO_STATUS_BLOCK,
		result: ^win.IO_STATUS_BLOCK,
	) -> win.NTSTATUS ---
}

IOCTL_AFD_POLL :: 0x0001_2024
SIO_BASE_HANDLE :: win.IOC_OUT | win.IOC_WS2 | 34
STATUS_PENDING :: 0x103
STATUS_CANCELLED :: 0xc000_0120
STATUS_NOT_FOUND :: 0xc000_0225

AFD_RECEIVE :: 0x01
AFD_SEND :: 0x04
AFD_DISCONNECT :: 0x08
AFD_ABORT :: 0x10
AFD_LOCAL_CLOSE :: 0x20
AFD_ACCEPT :: 0x80
AFD_CONNECT_FAIL :: 0x100

// Native AFD_POLL_INFO with exactly one AFD_POLL_HANDLE_INFO.
Afd_Info :: struct {
	timeout: i64,
	count, exclusive: u32,
	base: win.SOCKET,
	events: u32,
	status: win.NTSTATUS,
}

#assert(offset_of(Afd_Info, base) == 16)
#assert(size_of(Afd_Info) == 32)

@(require_results)
afd_open :: proc(port: win.HANDLE) -> (win.HANDLE, Error) {
	// A named helper endpoint opens AFD without a Winsock transport EA.
	path := [?]u16{'\\', 'D', 'e', 'v', 'i', 'c', 'e', '\\', 'A', 'f', 'd', '\\', 'O', 'n', 'a', 'z'}
	name := win.UNICODE_STRING{Length = size_of(path), MaximumLength = size_of(path), Buffer = raw_data(path[:])}
	attrs := win.OBJECT_ATTRIBUTES{Length = size_of(win.OBJECT_ATTRIBUTES), ObjectName = &name}
	handle: win.HANDLE
	status: win.IO_STATUS_BLOCK
	if win.NtCreateFile(&handle, win.SYNCHRONIZE, &attrs, &status, nil, 0,
	                    win.FILE_SHARE_READ | win.FILE_SHARE_WRITE, win.FILE_OPEN, 0, nil, 0) != 0 {
		return nil, .System
	}
	// Keep completion packets even for polls satisfied synchronously.
	if win.CreateIoCompletionPort(handle, port, 1, 0) == nil ||
	   !win.SetFileCompletionNotificationModes(handle, win.FILE_SKIP_SET_EVENT_ON_HANDLE) {
		_ = win.CloseHandle(handle)
		return nil, .System
	}
	return handle, .None
}

@(require_results)
afd_base :: proc(sock: win.SOCKET) -> (win.SOCKET, Error) {
	base: win.SOCKET
	n: win.DWORD
	if win.WSAIoctl(sock, SIO_BASE_HANDLE, nil, 0, &base, size_of(base), &n, nil, nil) != 0 ||
	   n != size_of(base) || base == win.INVALID_SOCKET {
		return 0, .System
	}
	return base, .None
}

@(require_results)
afd_submit :: proc(r: ^Win_Poll) -> Error {
	r.info = {timeout = max(i64), count = 1, base = r.base, events = r.interest}
	r.io = {}
	r.io.Status = STATUS_PENDING
	// ApcContext comes back as lpOverlapped. This stable request and both
	// driver buffers remain reserved until that exact packet is dequeued.
	status := win.NtDeviceIoControlFile(r.afd, nil, nil, r, &r.io, IOCTL_AFD_POLL,
	                                   &r.info, size_of(r.info), &r.info, size_of(r.info))
	if status != 0 && status != STATUS_PENDING {
		return .System
	}
	return .None
}

@(require_results)
afd_cancel :: proc(r: ^Win_Poll) -> Error {
	if r.issued == 0 || r.cancelling {
		return .None
	}
	// A completed request already has its packet queued. Cancelling it
	// would only race the driver-owned IOSB, so leave it to be dequeued.
	if u32(r.io.Status) != STATUS_PENDING {
		return .None
	}
	result: win.IO_STATUS_BLOCK
	// A completed request may already have a packet in this very batch.
	status := NtCancelIoFileEx(r.afd, &r.io, &result)
	if status != 0 && u32(status) != STATUS_NOT_FOUND {
		return .System
	}
	r.cancelling = true
	return .None
}

// Both address types fit the aligned storage. Copy the network-order bytes
// by value and pass the exact native length to bind/connect.
Win_Address :: struct #raw_union {
	storage: win.SOCKADDR_STORAGE_LH,
	v4: win.sockaddr_in,
	v6: win.sockaddr_in6,
}

@(require_results)
win_socket_error :: proc(sock: win.SOCKET) -> bool {
	value: i32
	n: i32 = size_of(value)
	// Winsock writes at most n bytes to this aligned stack integer.
	rc := win.getsockopt(sock, win.SOL_SOCKET, win.SO_ERROR, cast([^]win.CHAR)&value, &n)
	return rc == 0 && n == size_of(value) && value == 0
}

@(require_results)
win_send :: proc(sock: win.SOCKET, prefix, data: []u8) -> (int, Error) {
	// The cork is at most 16 KiB. Keep the combined count within INT_MAX.
	// Synchronous WSASend only borrows the two byte slices for this call.
	n := min(len(data), int(max(i32)) - len(prefix))
	buf := [2]win.WSABUF{
		{len = u32(len(prefix)), buf = raw_data(prefix)},
		{len = u32(n), buf = raw_data(data)},
	}
	first := 0
	if len(prefix) == 0 {
		first = 1
	}
	for {
		sent: win.DWORD
		if win.WSASend(sock, &buf[first], u32(2 - first), &sent, 0, nil, nil) == 0 {
			return int(sent), .None
		}
		switch win.WSAGetLastError() {
		case win.WSAEINTR:
			continue
		case win.WSAEWOULDBLOCK:
			return 0, .None
		case:
			return 0, .System
		}
	}
}
