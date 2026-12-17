// Async SFTP over an onaz:net/ssh Async_Session channel: client pump and
// FS_Server bridge driven by net/loop channel callbacks with reusable buffers.
package sftp

import "base:runtime"
import "onaz:net/ssh"

@(private)
ASYNC_SFTP_RECV_SLACK :: 64 * 1024 + 64

@(private)
ASYNC_SFTP_QUEUE_MIN :: 64 * 1024

@(private)
ASYNC_SFTP_QUEUE_CAP :: 4 * 1024 * 1024

@(private)
Async_Byte_Queue :: struct {
	buf:       []byte,
	start:     int,
	len:       int,
	allocator: runtime.Allocator,
}

@(private, require_results)
async_byte_queue_init :: proc(q: ^Async_Byte_Queue, capacity: int, allocator: runtime.Allocator) -> Error {
	if q == nil || capacity <= 0 {
		return .Invalid_Argument
	}
	buf, aerr := make([]byte, capacity, allocator)
	if aerr != nil || len(buf) != capacity {
		if len(buf) > 0 {
			delete(buf, allocator)
		}
		return .Out_Of_Memory
	}
	q^ = Async_Byte_Queue{buf = buf, allocator = allocator}
	return .None
}

@(private)
async_byte_queue_destroy :: proc(q: ^Async_Byte_Queue) {
	if q == nil {
		return
	}
	if len(q.buf) > 0 {
		delete(q.buf, q.allocator)
	}
	q^ = {}
}

@(private, require_results)
async_byte_queue_push :: proc(q: ^Async_Byte_Queue, data: []byte) -> Error {
	if q == nil || len(data) == 0 {
		return .None
	}
	if q.len == 0 {
		q.start = 0
	}
	need_total := q.start + q.len + len(data)
	if need_total > len(q.buf) && q.start > 0 {
		if q.len > 0 {
			copy(q.buf[:q.len], q.buf[q.start:q.start + q.len])
		}
		q.start = 0
		need_total = q.len + len(data)
	}
	if need_total > len(q.buf) {
		new_cap := len(q.buf) * 2
		if new_cap < need_total {
			new_cap = need_total
		}
		if new_cap < ASYNC_SFTP_QUEUE_MIN {
			new_cap = ASYNC_SFTP_QUEUE_MIN
		}
		buf, aerr := make([]byte, new_cap, q.allocator)
		if aerr != nil || len(buf) != new_cap {
			if len(buf) > 0 {
				delete(buf, q.allocator)
			}
			return .Out_Of_Memory
		}
		if q.len > 0 {
			copy(buf[:q.len], q.buf[q.start:q.start + q.len])
		}
		if len(q.buf) > 0 {
			delete(q.buf, q.allocator)
		}
		q.buf = buf
		q.start = 0
	}
	dst := q.buf[q.start + q.len:q.start + q.len + len(data)]
	copy(dst, data)
	q.len += len(data)
	return .None
}

@(private)
async_byte_queue_consume :: proc(q: ^Async_Byte_Queue, n: int) {
	if q == nil || n <= 0 {
		return
	}
	if n >= q.len {
		q.start = 0
		q.len = 0
		return
	}
	q.start += n
	q.len -= n
}

@(private)
async_byte_queue_data :: proc(q: ^Async_Byte_Queue) -> []byte {
	if q == nil || q.len <= 0 {
		return nil
	}
	return q.buf[q.start:q.start + q.len]
}

@(private, require_results)
async_queue_capacity :: proc(pipeline_depth, item_size: int) -> int {
	depth := pipeline_depth
	if depth <= 0 {
		depth = DEFAULT_PIPELINE_DEPTH
	}
	size := item_size
	if size <= 0 {
		size = DEFAULT_BLOCK_SIZE
	}
	if size > ASYNC_SFTP_QUEUE_CAP {
		return ASYNC_SFTP_QUEUE_CAP
	}
	unit := size + 256
	if unit <= 0 || depth > ASYNC_SFTP_QUEUE_CAP / unit {
		return ASYNC_SFTP_QUEUE_CAP
	}
	capacity := depth * unit
	if capacity < ASYNC_SFTP_QUEUE_MIN {
		capacity = ASYNC_SFTP_QUEUE_MIN
	}
	if capacity > ASYNC_SFTP_QUEUE_CAP {
		capacity = ASYNC_SFTP_QUEUE_CAP
	}
	return capacity
}

@(private, require_results)
async_recv_size :: proc(max_packet, chan_max: int) -> int {
	mp := max_packet
	if mp <= 0 {
		mp = MAX_PACKET_SIZE
	}
	cm := chan_max
	if cm <= 0 {
		cm = int(ssh.DEFAULT_CHANNEL_MAX_PACKET)
	}
	if mp > max(int) - cm - 68 {
		return 0
	}
	return mp + cm + 68
}

// Async_SFTP_Callbacks receives async client lifecycle and reply events.
// Every slice in Reply_Event borrows the client receive buffer until the
// next async_client_on_channel_event call.
Async_SFTP_Callbacks :: struct {
	on_ready:  proc(a: ^Async_Client, user_data: rawptr),
	on_reply:  proc(a: ^Async_Client, ev: Reply_Event, user_data: rawptr),
	on_error:  proc(a: ^Async_Client, err: Error, user_data: rawptr),
	on_close:  proc(a: ^Async_Client, user_data: rawptr),
	user_data: rawptr,
}

@(private)
Async_Client_State :: enum u8 {
	Uninitialized,
	Inited,
	Attached,
	Awaiting_Version,
	Ready,
	Closed,
	Failed,
}

// Async_Client pumps a sans-I/O Client over one ssh.Async_Session channel.
Async_Client :: struct {
	client:             Client,
	session:            ^ssh.Async_Session,
	channel:            ssh.Channel_Handle,
	remote_channel_id:  u32,
	have_remote_channel: bool,
	subsystem_sent:     bool,
	state:              Async_Client_State,
	cbs:                Async_SFTP_Callbacks,
	recv_buf:           []byte,
	recv_len:           int,
	send_buf:           []byte,
	pending:            Async_Byte_Queue,
	allocator:          runtime.Allocator,
	error_notified:     bool,
	close_notified:     bool,
	destroying:         bool,
}

@(private)
async_client_release :: proc(a: ^Async_Client) {
	async_byte_queue_destroy(&a.pending)
	if len(a.recv_buf) > 0 {
		delete(a.recv_buf, a.allocator)
	}
	if len(a.send_buf) > 0 {
		delete(a.send_buf, a.allocator)
	}
	if len(a.client.slots) > 0 || len(a.client.free_indices) > 0 {
		client_destroy(&a.client)
	}
	a^ = {}
}

@(private)
async_client_active :: proc(a: ^Async_Client) -> bool {
	return a != nil && !a.destroying && a.state != .Closed && a.state != .Failed &&
		a.state != .Uninitialized
}

@(private)
async_client_notify_close :: proc(a: ^Async_Client) {
	if a == nil || a.close_notified {
		return
	}
	a.close_notified = true
	a.state = .Closed
	if !a.destroying && a.cbs.on_close != nil {
		a.cbs.on_close(a, a.cbs.user_data)
	}
}

@(private)
async_client_fail :: proc(a: ^Async_Client, err: Error) {
	if a == nil || a.destroying || a.state == .Closed || a.state == .Failed {
		return
	}
	a.state = .Failed
	if !a.error_notified {
		a.error_notified = true
		if a.cbs.on_error != nil {
			a.cbs.on_error(a, err, a.cbs.user_data)
		}
	}
	if a.destroying || a.state == .Closed {
		return
	}
	if a.session != nil && a.channel != 0 {
		_ = ssh.async_session_send_channel_close(a.session, a.channel)
	}
	async_client_notify_close(a)
}

// async_client_init allocates the client slot table and reusable buffers once.
@(require_results)
async_client_init :: proc(
	a: ^Async_Client,
	config := Client_Config{},
	cbs := Async_SFTP_Callbacks{},
	allocator := context.allocator,
) -> Error {
	if a == nil || a.state != .Uninitialized || len(a.client.slots) > 0 {
		return .Invalid_Argument
	}
	alloc := allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	a^ = Async_Client{}
	a.allocator = alloc
	a.cbs = cbs
	if cerr := client_init(&a.client, config, alloc); cerr != .None {
		a^ = {}
		return cerr
	}
	recv_size := async_recv_size(a.client.config.max_packet_size, int(ssh.DEFAULT_CHANNEL_MAX_PACKET))
	recv, rerr := make([]byte, recv_size, alloc)
	if rerr != nil || len(recv) != recv_size {
		if len(recv) > 0 {
			delete(recv, alloc)
		}
		async_client_release(a)
		return .Out_Of_Memory
	}
	a.recv_buf = recv
	send_size := a.client.config.max_packet_size + 16
	send, serr := make([]byte, send_size, alloc)
	if serr != nil || len(send) != send_size {
		if len(send) > 0 {
			delete(send, alloc)
		}
		async_client_release(a)
		return .Out_Of_Memory
	}
	a.send_buf = send
	queue_cap := async_queue_capacity(a.client.config.pipeline_depth, a.client.config.block_size)
	if qerr := async_byte_queue_init(&a.pending, queue_cap, alloc); qerr != .None {
		async_client_release(a)
		return qerr
	}
	a.state = .Inited
	return .None
}

// async_client_destroy releases all buffers, slots and queued bytes.
async_client_destroy :: proc(a: ^Async_Client) {
	if a == nil {
		return
	}
	if a.state == .Uninitialized && a.allocator.procedure == nil {
		return
	}
	a.destroying = true
	async_client_release(a)
}

// async_client_attach_channel binds the client to an open session channel.
// remote_channel_id is optional; on_channel_event learns it from Open_Confirm.
@(require_results)
async_client_attach_channel :: proc(
	a: ^Async_Client,
	session: ^ssh.Async_Session,
	handle: ssh.Channel_Handle,
	remote_channel_id: u32 = 0,
) -> Error {
	if a == nil || session == nil || handle == 0 {
		return .Invalid_Argument
	}
	if a.state != .Inited {
		return .Invalid_State
	}
	need := async_recv_size(a.client.config.max_packet_size, int(session.channels.cfg.max_packet_size))
	if need <= 0 {
		return .Out_Of_Memory
	}
	if need > len(a.recv_buf) {
		buf, aerr := make([]byte, need, a.allocator)
		if aerr != nil || len(buf) != need {
			if len(buf) > 0 {
				delete(buf, a.allocator)
			}
			return .Out_Of_Memory
		}
		if a.recv_len > 0 {
			copy(buf[:a.recv_len], a.recv_buf[:a.recv_len])
		}
		if len(a.recv_buf) > 0 {
			delete(a.recv_buf, a.allocator)
		}
		a.recv_buf = buf
	}
	a.session = session
	a.channel = handle
	a.remote_channel_id = remote_channel_id
	if remote_channel_id != 0 {
		a.have_remote_channel = true
	}
	a.state = .Attached
	return .None
}

@(private, require_results)
async_client_send_subsystem :: proc(a: ^Async_Client, name: string) -> Error {
	if a == nil || a.session == nil || !a.have_remote_channel {
		return .Invalid_State
	}
	payload: [128]byte
	w: ssh.Wire_Writer
	ssh.writer_init(&w, payload[:])
	if err := ssh.writer_u8(&w, ssh.SSH_MSG_CHANNEL_REQUEST); err != ssh.Error.None {
		return ssh_map_err(err)
	}
	if err := ssh.writer_u32(&w, a.remote_channel_id); err != ssh.Error.None {
		return ssh_map_err(err)
	}
	if err := ssh.writer_string_str(&w, "subsystem"); err != ssh.Error.None {
		return ssh_map_err(err)
	}
	if err := ssh.writer_bool(&w, false); err != ssh.Error.None {
		return ssh_map_err(err)
	}
	if err := ssh.writer_string_str(&w, name); err != ssh.Error.None {
		return ssh_map_err(err)
	}
	serr := ssh.async_session_send_packet(a.session, payload[:ssh.writer_len(&w)])
	return ssh_map_err(serr)
}

@(private, require_results)
async_client_append_recv :: proc(a: ^Async_Client, data: []byte) -> Error {
	if len(data) == 0 {
		return .None
	}
	if len(data) > len(a.recv_buf) - a.recv_len {
		return .Output_Too_Small
	}
	copy(a.recv_buf[a.recv_len:a.recv_len + len(data)], data)
	a.recv_len += len(data)
	return .None
}

@(private)
async_client_process :: proc(a: ^Async_Client) {
	for a.recv_len > 0 && async_client_active(a) {
		consumed, ev, ferr := client_feed(&a.client, a.recv_buf[:a.recv_len])
		if ferr == .Need_More_Data {
			break
		}
		if ferr != .None {
			async_client_fail(a, ferr)
			return
		}
		if consumed <= 0 || consumed > a.recv_len {
			async_client_fail(a, .Protocol_Error)
			return
		}
		if ev.kind == .Version {
			a.state = .Ready
			if a.cbs.on_ready != nil {
				a.cbs.on_ready(a, a.cbs.user_data)
			}
		} else if a.cbs.on_reply != nil {
			a.cbs.on_reply(a, ev, a.cbs.user_data)
		}
		if a.destroying || a.state == .Closed || a.state == .Failed {
			return
		}
		rem := a.recv_len - consumed
		if rem > 0 {
			copy(a.recv_buf[:rem], a.recv_buf[consumed:a.recv_len])
		}
		a.recv_len = rem
	}
}

@(private, require_results)
async_client_drain :: proc(a: ^Async_Client) -> Error {
	for a.pending.len > 0 && async_client_active(a) {
		info, ierr := ssh.channel_get_info(&a.session.channels, a.channel)
		if ierr != .None {
			return ssh_map_err(ierr)
		}
		if info.state != .Open {
			return .IO_Error
		}
		avail := int(info.remote_window)
		if avail <= 0 {
			return .None
		}
		max_chunk := int(info.remote_max_packet)
		if max_chunk <= 0 {
			max_chunk = avail
		}
		n := min(a.pending.len, min(avail, max_chunk))
		if n <= 0 {
			return .Protocol_Error
		}
		data := a.pending.buf[a.pending.start:a.pending.start + n]
		serr := ssh.async_session_send_channel_data(a.session, a.channel, data)
		if serr != .None {
			return ssh_map_err(serr)
		}
		async_byte_queue_consume(&a.pending, n)
	}
	return .None
}

// async_client_on_channel_event pumps one SSH channel event into the client.
async_client_on_channel_event :: proc(a: ^Async_Client, ev: ssh.Channel_Event) {
	if a == nil || a.session == nil || ev.handle != a.channel {
		return
	}
	if a.destroying || a.state == .Closed || a.state == .Failed || a.state == .Uninitialized {
		return
	}
	switch ev.kind {
	case .Open_Confirm:
		a.remote_channel_id = ev.sender_channel
		a.have_remote_channel = true
	case .Window_Adjust:
		if derr := async_client_drain(a); derr != .None {
			async_client_fail(a, derr)
		}
	case .Data:
		if len(ev.data) > 0 {
			if aerr := async_client_append_recv(a, ev.data); aerr != .None {
				async_client_fail(a, aerr)
				return
			}
			async_client_process(a)
		}
	case .Extended_Data:
	case .EOF, .Close:
		async_client_notify_close(a)
	case .None, .Open_Request, .Open_Failure, .Request, .Request_Success, .Request_Failure:
	}
}

// async_client_send_init requests the SFTP subsystem and sends SSH_FXP_INIT.
@(require_results)
async_client_send_init :: proc(a: ^Async_Client) -> Error {
	if a == nil || a.session == nil || a.state != .Attached || a.client.state != .Uninitialized {
		return .Invalid_State
	}
	if !a.subsystem_sent {
		if err := async_client_send_subsystem(a, "sftp"); err != .None {
			async_client_fail(a, err)
			return err
		}
		a.subsystem_sent = true
	}
	written, werr := client_write_init(&a.client, a.send_buf)
	if werr != .None {
		async_client_fail(a, werr)
		return werr
	}
	a.state = .Awaiting_Version
	if ferr := async_client_flush(a, written); ferr != .None {
		return ferr
	}
	return .None
}

// async_client_flush queues send_buf[:written] and sends what the channel window allows.
@(require_results)
async_client_flush :: proc(a: ^Async_Client, written: int) -> Error {
	if a == nil || written < 0 || written > len(a.send_buf) {
		return .Invalid_Argument
	}
	if a.destroying || (a.state != .Awaiting_Version && a.state != .Ready) {
		return .Invalid_State
	}
	if written == 0 {
		return .None
	}
	if perr := async_byte_queue_push(&a.pending, a.send_buf[:written]); perr != .None {
		async_client_fail(a, perr)
		return perr
	}
	if derr := async_client_drain(a); derr != .None {
		async_client_fail(a, derr)
		return derr
	}
	return .None
}

// Async_Server_Bridge pumps one Server and FS_Server over an SSH channel.
Async_Server_Bridge :: struct {
	session:     ^ssh.Async_Session,
	channel:     ssh.Channel_Handle,
	server:      Server,
	fs:          ^FS_Server,
	recv_buf:    []byte,
	recv_len:    int,
	send_buf:    []byte,
	pending:     Async_Byte_Queue,
	allocator:   runtime.Allocator,
	error:       Error,
	failed:      bool,
	closed:      bool,
	destroying:  bool,
}

@(private)
async_server_bridge_release :: proc(b: ^Async_Server_Bridge) {
	async_byte_queue_destroy(&b.pending)
	if len(b.recv_buf) > 0 {
		delete(b.recv_buf, b.allocator)
	}
	if len(b.send_buf) > 0 {
		delete(b.send_buf, b.allocator)
	}
	b^ = {}
}

// async_server_bridge_init prepares the server parser and reusable buffers.
@(require_results)
async_server_bridge_init :: proc(
	b: ^Async_Server_Bridge,
	session: ^ssh.Async_Session,
	handle: ssh.Channel_Handle,
	fs: ^FS_Server,
	allocator := context.allocator,
) -> Error {
	if b == nil || session == nil || handle == 0 || fs == nil {
		return .Invalid_Argument
	}
	if b.session != nil || len(b.recv_buf) > 0 {
		return .Invalid_State
	}
	alloc := allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	b^ = Async_Server_Bridge{}
	b.allocator = alloc
	if serr := server_init(&b.server, MAX_PACKET_SIZE); serr != .None {
		b^ = {}
		return serr
	}
	recv_size := async_recv_size(MAX_PACKET_SIZE, int(session.channels.cfg.max_packet_size))
	if recv_size <= 0 {
		b^ = {}
		return .Out_Of_Memory
	}
	recv, rerr := make([]byte, recv_size, alloc)
	if rerr != nil || len(recv) != recv_size {
		if len(recv) > 0 {
			delete(recv, alloc)
		}
		b^ = {}
		return .Out_Of_Memory
	}
	b.recv_buf = recv
	send_size := MAX_PACKET_SIZE + 16
	send, serr2 := make([]byte, send_size, alloc)
	if serr2 != nil || len(send) != send_size {
		if len(send) > 0 {
			delete(send, alloc)
		}
		async_server_bridge_release(b)
		return .Out_Of_Memory
	}
	b.send_buf = send
	item := DEFAULT_BLOCK_SIZE
	max_read := int(fs.limits.max_read_len)
	max_write := int(fs.limits.max_write_len)
	if max_read > item {
		item = max_read
	}
	if max_write > item {
		item = max_write
	}
	if item > MAX_PACKET_SIZE {
		item = MAX_PACKET_SIZE
	}
	queue_cap := async_queue_capacity(DEFAULT_PIPELINE_DEPTH, item)
	if qerr := async_byte_queue_init(&b.pending, queue_cap, alloc); qerr != .None {
		async_server_bridge_release(b)
		return qerr
	}
	b.session = session
	b.channel = handle
	b.fs = fs
	return .None
}

// async_server_bridge_destroy releases all bridge buffers and queued replies.
async_server_bridge_destroy :: proc(b: ^Async_Server_Bridge) {
	if b == nil {
		return
	}
	if b.session == nil && len(b.recv_buf) == 0 && len(b.send_buf) == 0 && len(b.pending.buf) == 0 {
		return
	}
	b.destroying = true
	async_server_bridge_release(b)
}

@(private)
async_server_bridge_fail :: proc(b: ^Async_Server_Bridge, err: Error) {
	if b == nil || b.failed || b.destroying {
		return
	}
	b.failed = true
	b.error = err
	if b.session != nil && b.channel != 0 {
		_ = ssh.async_session_send_channel_close(b.session, b.channel)
	}
}

@(private, require_results)
async_server_bridge_drain :: proc(b: ^Async_Server_Bridge) -> Error {
	for b.pending.len > 0 && !b.failed && !b.destroying {
		info, ierr := ssh.channel_get_info(&b.session.channels, b.channel)
		if ierr != .None {
			return ssh_map_err(ierr)
		}
		if info.state != .Open {
			return .IO_Error
		}
		avail := int(info.remote_window)
		if avail <= 0 {
			return .None
		}
		max_chunk := int(info.remote_max_packet)
		if max_chunk <= 0 {
			max_chunk = avail
		}
		n := min(b.pending.len, min(avail, max_chunk))
		if n <= 0 {
			return .Protocol_Error
		}
		data := b.pending.buf[b.pending.start:b.pending.start + n]
		serr := ssh.async_session_send_channel_data(b.session, b.channel, data)
		if serr != .None {
			return ssh_map_err(serr)
		}
		async_byte_queue_consume(&b.pending, n)
	}
	return .None
}

@(private, require_results)
async_server_bridge_append_recv :: proc(b: ^Async_Server_Bridge, data: []byte) -> Error {
	if len(data) == 0 {
		return .None
	}
	if len(data) > len(b.recv_buf) - b.recv_len {
		return .Output_Too_Small
	}
	copy(b.recv_buf[b.recv_len:b.recv_len + len(data)], data)
	b.recv_len += len(data)
	return .None
}

@(private)
async_server_bridge_process :: proc(b: ^Async_Server_Bridge) {
	for b.recv_len > 0 && !b.failed && !b.closed && !b.destroying {
		consumed, sw, req, has_req, ferr := server_feed(
			&b.server,
			b.recv_buf[:b.recv_len],
			b.send_buf,
		)
		if ferr == .Need_More_Data {
			break
		}
		if ferr != .None {
			async_server_bridge_fail(b, ferr)
			return
		}
		written := sw
		if has_req {
			n, herr := fs_server_handle(b.fs, req, b.send_buf)
			if herr != .None {
				async_server_bridge_fail(b, herr)
				return
			}
			written = n
		}
		if consumed <= 0 || consumed > b.recv_len {
			async_server_bridge_fail(b, .Protocol_Error)
			return
		}
		rem := b.recv_len - consumed
		if rem > 0 {
			copy(b.recv_buf[:rem], b.recv_buf[consumed:b.recv_len])
		}
		b.recv_len = rem
		if written > 0 {
			if perr := async_byte_queue_push(&b.pending, b.send_buf[:written]); perr != .None {
				async_server_bridge_fail(b, perr)
				return
			}
			if derr := async_server_bridge_drain(b); derr != .None {
				async_server_bridge_fail(b, derr)
				return
			}
		}
	}
}

// async_server_bridge_on_channel_event pumps one SSH channel event into Server.
async_server_bridge_on_channel_event :: proc(b: ^Async_Server_Bridge, ev: ssh.Channel_Event) {
	if b == nil || b.session == nil || ev.handle != b.channel {
		return
	}
	if b.failed || b.closed || b.destroying {
		return
	}
	switch ev.kind {
	case .Window_Adjust:
		if derr := async_server_bridge_drain(b); derr != .None {
			async_server_bridge_fail(b, derr)
		}
	case .Data:
		if len(ev.data) > 0 {
			if aerr := async_server_bridge_append_recv(b, ev.data); aerr != .None {
				async_server_bridge_fail(b, aerr)
				return
			}
			async_server_bridge_process(b)
		}
	case .Extended_Data:
	case .EOF, .Close:
		b.closed = true
	case .None, .Open_Request, .Open_Confirm, .Open_Failure, .Request,
	     .Request_Success, .Request_Failure:
	}
}
