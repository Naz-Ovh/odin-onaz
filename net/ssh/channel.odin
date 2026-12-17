// Sans-I/O SSH connection protocol (RFC 4254 and OpenSSH extensions):
// fixed generational channel table, strict window flow control, channel
// requests, subsystems and TCP/Unix-socket forwarding helpers.
package ssh

import "core:mem"

// Channel_Handle is a generational handle into a Channel_Manager table;
// zero is invalid and stale handles never match a reused slot.
Channel_Handle :: distinct u64

// Channel_Config configures a Channel_Manager's table and per-channel limits.
Channel_Config :: struct {
	max_channels:    int,
	initial_window:  u32,
	max_packet_size: u32,
}

// Channel_State is the lifecycle state of one channel slot.
Channel_State :: enum u8 {
	Free,
	Opening,
	Open,
	Closing,
}

// Channel_Event_Kind classifies a channel_handle_packet result.
Channel_Event_Kind :: enum u8 {
	None,
	Open_Request,
	Open_Confirm,
	Open_Failure,
	Data,
	Extended_Data,
	Window_Adjust,
	EOF,
	Close,
	Request,
	Request_Success,
	Request_Failure,
}

// Channel_Event reports one channel result; slices borrow the packet buffer
// until the next channel_handle_packet call.
Channel_Event :: struct {
	kind:             Channel_Event_Kind,
	handle:           Channel_Handle,
	open_type:        []u8,
	sender_channel:   u32,
	open_host:        []u8,
	open_port:        u32,
	open_origin_host: []u8,
	open_origin_port: u32,
	open_socket_path: []u8,
	window:           u32,
	max_packet:       u32,
	reason:           u32,
	description:      []u8,
	ext_type:         u32,
	data:             []u8,
	window_bytes:     u32,
	request_type:     []u8,
	want_reply:       bool,
	request_data:     []u8,
	exit_status:      u32,
	has_exit_status:  bool,
}

// Channel_Info is a read-only snapshot of one channel's window and limits.
Channel_Info :: struct {
	state:             Channel_State,
	local_window:      u32,
	remote_window:     u32,
	local_max_packet:  u32,
	remote_max_packet: u32,
}

@(private)
Channel :: struct {
	gen:               u32,
	state:             Channel_State,
	incoming:          bool,
	local_id:          u32,
	remote_id:         u32,
	remote_known:      bool,
	local_window:      u32,
	local_max_packet:  u32,
	remote_window:     u32,
	remote_max_packet: u32,
	close_sent:        bool,
	close_recv:        bool,
	exit_status:       u32,
	has_exit_status:   bool,
}

// Channel_Manager owns a flat fixed channel table and reusable send scratch.
Channel_Manager :: struct {
	channels:      []Channel,
	scratch:       []u8,
	cfg:           Channel_Config,
	allocator:     mem.Allocator,
	initialized:   bool,
	next_local_id: u32,
}

DEFAULT_CHANNEL_COUNT :: 16
DEFAULT_CHANNEL_INITIAL_WINDOW :: u32(24576)
DEFAULT_CHANNEL_MAX_PACKET :: u32(32768)
MAX_CHANNEL_COUNT :: 4096
SSH_EXTENDED_DATA_STDERR :: u32(1)
SSH_OPEN_ADMINISTRATIVELY_PROHIBITED :: u32(1)
SSH_OPEN_CONNECT_FAILED :: u32(2)
SSH_OPEN_UNKNOWN_CHANNEL_TYPE :: u32(3)
SSH_OPEN_RESOURCE_SHORTAGE :: u32(4)

// channel_default_config fills the low-RAM Dropbear-like defaults.
@(require_results)
channel_default_config :: proc() -> Channel_Config {
	return Channel_Config{
		max_channels    = DEFAULT_CHANNEL_COUNT,
		initial_window  = DEFAULT_CHANNEL_INITIAL_WINDOW,
		max_packet_size = DEFAULT_CHANNEL_MAX_PACKET,
	}
}

// channel_manager_init validates cfg and allocates the fixed channel table.
@(require_results)
channel_manager_init :: proc(
	m: ^Channel_Manager,
	cfg: Channel_Config,
	allocator := context.allocator,
) -> Error {
	if m == nil {
		return .Invalid_Argument
	}
	m^ = {}
	out_cfg := cfg
	if out_cfg.max_channels == 0 {
		out_cfg.max_channels = DEFAULT_CHANNEL_COUNT
	}
	if out_cfg.initial_window == 0 {
		out_cfg.initial_window = DEFAULT_CHANNEL_INITIAL_WINDOW
	}
	if out_cfg.max_packet_size == 0 {
		out_cfg.max_packet_size = DEFAULT_CHANNEL_MAX_PACKET
	}
	if out_cfg.max_channels < 0 || out_cfg.max_channels > MAX_CHANNEL_COUNT {
		return .Invalid_Argument
	}
	if u64(out_cfg.max_packet_size) + 32 > u64(max(int)) {
		return .Invalid_Argument
	}
	channels := make([]Channel, out_cfg.max_channels, allocator)
	if len(channels) != out_cfg.max_channels {
		return .Out_Of_Memory
	}
	scratch := make([]u8, int(out_cfg.max_packet_size) + 32, allocator)
	if len(scratch) != int(out_cfg.max_packet_size) + 32 {
		delete(channels, allocator)
		return .Out_Of_Memory
	}
	m.channels = channels
	m.scratch = scratch
	m.cfg = out_cfg
	m.allocator = allocator
	m.initialized = true
	return .None
}

// channel_manager_destroy frees the table and scratch and zeroes m.
channel_manager_destroy :: proc(m: ^Channel_Manager) {
	if m == nil {
		return
	}
	if len(m.channels) > 0 {
		delete(m.channels, m.allocator)
	}
	if len(m.scratch) > 0 {
		delete(m.scratch, m.allocator)
	}
	m^ = {}
}

@(private, require_results)
channel_make_handle :: proc(index: int, gen: u32) -> Channel_Handle {
	return Channel_Handle((u64(gen) << 32) | u64(index + 1))
}

@(private, require_results)
channel_lookup :: proc(m: ^Channel_Manager, h: Channel_Handle) -> (idx: int, err: Error) {
	if m == nil || !m.initialized {
		return 0, .Invalid_State
	}
	v := u64(h)
	lo := u32(v)
	gen := u32(v >> 32)
	if lo == 0 || gen == 0 {
		return 0, .Channel_Closed
	}
	idx = int(lo - 1)
	if idx < 0 || idx >= len(m.channels) {
		return 0, .Channel_Closed
	}
	ch := &m.channels[idx]
	if ch.state == .Free || ch.gen != gen {
		return 0, .Channel_Closed
	}
	return idx, .None
}

@(private, require_results)
channel_alloc_local :: proc(m: ^Channel_Manager) -> (idx: int, handle: Channel_Handle, err: Error) {
	if m == nil || !m.initialized {
		return 0, 0, .Invalid_State
	}
	slot := -1
	for i in 0 ..< len(m.channels) {
		if m.channels[i].state == .Free {
			slot = i
			break
		}
	}
	if slot < 0 {
		return 0, 0, .Channel_Full
	}
	ch := &m.channels[slot]
	gen := ch.gen + 1
	if gen == 0 {
		gen = 1
	}
	ch^ = {}
	ch.gen = gen
	ch.state = .Opening
	ch.local_id = m.next_local_id
	m.next_local_id += 1
	ch.local_window = m.cfg.initial_window
	ch.local_max_packet = m.cfg.max_packet_size
	return slot, channel_make_handle(slot, gen), .None
}

@(private)
channel_release :: proc(m: ^Channel_Manager, idx: int) {
	gen := m.channels[idx].gen
	m.channels[idx] = {}
	m.channels[idx].gen = gen
	m.channels[idx].state = .Free
}

@(private, require_results)
channel_find_local :: proc(m: ^Channel_Manager, local_id: u32) -> (idx: int, err: Error) {
	for i in 0 ..< len(m.channels) {
		ch := &m.channels[i]
		if ch.state != .Free && ch.local_id == local_id {
			return i, .None
		}
	}
	return 0, .Channel_Closed
}

// channel_get_info returns a snapshot of one channel's window and limits.
@(require_results)
channel_get_info :: proc(m: ^Channel_Manager, h: Channel_Handle) -> (info: Channel_Info, err: Error) {
	idx, lerr := channel_lookup(m, h)
	if lerr != .None {
		return info, lerr
	}
	ch := &m.channels[idx]
	return Channel_Info{
		state             = ch.state,
		local_window      = ch.local_window,
		remote_window     = ch.remote_window,
		local_max_packet  = ch.local_max_packet,
		remote_max_packet = ch.remote_max_packet,
	}, .None
}

// channel_open_session sends a CHANNEL_OPEN for the "session" type.
@(require_results)
channel_open_session :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
) -> (handle: Channel_Handle, written: int, err: Error) {
	idx, h, aerr := channel_alloc_local(m)
	if aerr != .None {
		return 0, 0, aerr
	}
	ch := &m.channels[idx]
	payload: [256]u8 = {}
	w: Wire_Writer
	writer_init(&w, payload[:])
	if e := writer_u8(&w, SSH_MSG_CHANNEL_OPEN); e != .None {
		channel_release(m, idx)
		return 0, 0, e
	}
	if e := writer_string_str(&w, "session"); e != .None {
		channel_release(m, idx)
		return 0, 0, e
	}
	if e := writer_u32(&w, ch.local_id); e != .None {
		channel_release(m, idx)
		return 0, 0, e
	}
	if e := writer_u32(&w, ch.local_window); e != .None {
		channel_release(m, idx)
		return 0, 0, e
	}
	if e := writer_u32(&w, ch.local_max_packet); e != .None {
		channel_release(m, idx)
		return 0, 0, e
	}
	n, werr := transport_write_packet(t, send_buf, payload[:writer_len(&w)])
	if werr != .None {
		channel_release(m, idx)
		return 0, 0, werr
	}
	return h, n, .None
}

// channel_open_direct_tcpip sends a "direct-tcpip" CHANNEL_OPEN.
@(require_results)
channel_open_direct_tcpip :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	host: string,
	port: u32,
	origin_host: string,
	origin_port: u32,
) -> (handle: Channel_Handle, written: int, err: Error) {
	idx, h, aerr := channel_alloc_local(m)
	if aerr != .None {
		return 0, 0, aerr
	}
	ch := &m.channels[idx]
	w: Wire_Writer
	writer_init(&w, m.scratch[:])
	perr: Error = .None
	if writer_u8(&w, SSH_MSG_CHANNEL_OPEN) != .None ||
		writer_string_str(&w, "direct-tcpip") != .None ||
		writer_u32(&w, ch.local_id) != .None ||
		writer_u32(&w, ch.local_window) != .None ||
		writer_u32(&w, ch.local_max_packet) != .None ||
		writer_string_str(&w, host) != .None ||
		writer_u32(&w, port) != .None ||
		writer_string_str(&w, origin_host) != .None ||
		writer_u32(&w, origin_port) != .None {
		perr = .Output_Too_Small
	}
	if perr != .None {
		channel_release(m, idx)
		return 0, 0, perr
	}
	n, werr := transport_write_packet(t, send_buf, m.scratch[:writer_len(&w)])
	if werr != .None {
		channel_release(m, idx)
		return 0, 0, werr
	}
	return h, n, .None
}

// channel_open_direct_streamlocal sends a "direct-streamlocal@openssh.com"
// CHANNEL_OPEN with an empty reserved string.
@(require_results)
channel_open_direct_streamlocal :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	socket_path: string,
) -> (handle: Channel_Handle, written: int, err: Error) {
	idx, h, aerr := channel_alloc_local(m)
	if aerr != .None {
		return 0, 0, aerr
	}
	ch := &m.channels[idx]
	w: Wire_Writer
	writer_init(&w, m.scratch[:])
	if writer_u8(&w, SSH_MSG_CHANNEL_OPEN) != .None ||
		writer_string_str(&w, "direct-streamlocal@openssh.com") != .None ||
		writer_u32(&w, ch.local_id) != .None ||
		writer_u32(&w, ch.local_window) != .None ||
		writer_u32(&w, ch.local_max_packet) != .None ||
		writer_string_str(&w, socket_path) != .None ||
		writer_string_str(&w, "") != .None {
		channel_release(m, idx)
		return 0, 0, .Output_Too_Small
	}
	n, werr := transport_write_packet(t, send_buf, m.scratch[:writer_len(&w)])
	if werr != .None {
		channel_release(m, idx)
		return 0, 0, werr
	}
	return h, n, .None
}

// channel_send_data writes one CHANNEL_DATA packet after strict remote
// window and maximum-packet checks.
@(require_results)
channel_send_data :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	h: Channel_Handle,
	data: []u8,
) -> (written: int, err: Error) {
	idx, lerr := channel_lookup(m, h)
	if lerr != .None {
		return 0, lerr
	}
	ch := &m.channels[idx]
	if ch.state != .Open || !ch.remote_known {
		return 0, .Channel_Closed
	}
	n_data := u64(len(data))
	if n_data > u64(ch.remote_window) || n_data > u64(ch.remote_max_packet) {
		return 0, .Window_Exceeded
	}
	w: Wire_Writer
	writer_init(&w, m.scratch[:])
	if writer_u8(&w, SSH_MSG_CHANNEL_DATA) != .None ||
		writer_u32(&w, ch.remote_id) != .None ||
		writer_string(&w, data) != .None {
		return 0, .Output_Too_Small
	}
	n, werr := transport_write_packet(t, send_buf, m.scratch[:writer_len(&w)])
	if werr != .None {
		return 0, werr
	}
	ch.remote_window -= u32(len(data))
	return n, .None
}

// channel_send_ext_data writes one CHANNEL_EXTENDED_DATA packet.
@(require_results)
channel_send_ext_data :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	h: Channel_Handle,
	ext_type: u32,
	data: []u8,
) -> (written: int, err: Error) {
	idx, lerr := channel_lookup(m, h)
	if lerr != .None {
		return 0, lerr
	}
	ch := &m.channels[idx]
	if ch.state != .Open || !ch.remote_known {
		return 0, .Channel_Closed
	}
	n_data := u64(len(data))
	if n_data > u64(ch.remote_window) || n_data > u64(ch.remote_max_packet) {
		return 0, .Window_Exceeded
	}
	w: Wire_Writer
	writer_init(&w, m.scratch[:])
	if writer_u8(&w, SSH_MSG_CHANNEL_EXTENDED_DATA) != .None ||
		writer_u32(&w, ch.remote_id) != .None ||
		writer_u32(&w, ext_type) != .None ||
		writer_string(&w, data) != .None {
		return 0, .Output_Too_Small
	}
	n, werr := transport_write_packet(t, send_buf, m.scratch[:writer_len(&w)])
	if werr != .None {
		return 0, werr
	}
	ch.remote_window -= u32(len(data))
	return n, .None
}

// channel_send_window_adjust adds bytes to our receive window and sends
// CHANNEL_WINDOW_ADJUST, rejecting u32 wraparound.
@(require_results)
channel_send_window_adjust :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	h: Channel_Handle,
	bytes: u32,
) -> (written: int, err: Error) {
	idx, lerr := channel_lookup(m, h)
	if lerr != .None {
		return 0, lerr
	}
	if bytes == 0 {
		return 0, .Invalid_Argument
	}
	ch := &m.channels[idx]
	if ch.state != .Open || !ch.remote_known {
		return 0, .Channel_Closed
	}
	if u64(ch.local_window) + u64(bytes) > u64(max(u32)) {
		return 0, .Window_Exceeded
	}
	payload: [16]u8 = {}
	w: Wire_Writer
	writer_init(&w, payload[:])
	if writer_u8(&w, SSH_MSG_CHANNEL_WINDOW_ADJUST) != .None ||
		writer_u32(&w, ch.remote_id) != .None ||
		writer_u32(&w, bytes) != .None {
		return 0, .Output_Too_Small
	}
	n, werr := transport_write_packet(t, send_buf, payload[:writer_len(&w)])
	if werr != .None {
		return 0, werr
	}
	ch.local_window += bytes
	return n, .None
}

// channel_send_eof sends CHANNEL_EOF.
@(require_results)
channel_send_eof :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	h: Channel_Handle,
) -> (written: int, err: Error) {
	idx, lerr := channel_lookup(m, h)
	if lerr != .None {
		return 0, lerr
	}
	ch := &m.channels[idx]
	if !ch.remote_known || ch.state == .Opening || ch.state == .Free {
		return 0, .Channel_Closed
	}
	payload: [8]u8 = {}
	w: Wire_Writer
	writer_init(&w, payload[:])
	if writer_u8(&w, SSH_MSG_CHANNEL_EOF) != .None ||
		writer_u32(&w, ch.remote_id) != .None {
		return 0, .Output_Too_Small
	}
	return transport_write_packet(t, send_buf, payload[:writer_len(&w)])
}

// channel_send_close sends CHANNEL_CLOSE and releases the slot once both
// sides have closed.
@(require_results)
channel_send_close :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	h: Channel_Handle,
) -> (written: int, err: Error) {
	idx, lerr := channel_lookup(m, h)
	if lerr != .None {
		return 0, lerr
	}
	ch := &m.channels[idx]
	if !ch.remote_known || ch.state == .Free {
		return 0, .Channel_Closed
	}
	payload: [8]u8 = {}
	w: Wire_Writer
	writer_init(&w, payload[:])
	if writer_u8(&w, SSH_MSG_CHANNEL_CLOSE) != .None ||
		writer_u32(&w, ch.remote_id) != .None {
		return 0, .Output_Too_Small
	}
	n, werr := transport_write_packet(t, send_buf, payload[:writer_len(&w)])
	if werr != .None {
		return 0, werr
	}
	ch.close_sent = true
	ch.state = .Closing
	if ch.close_recv {
		channel_release(m, idx)
	}
	return n, .None
}

// global_request_tcpip_forward writes a "tcpip-forward" global request.
@(require_results)
global_request_tcpip_forward :: proc(
	t: ^Transport,
	send_buf: []u8,
	address: string,
	port: u32,
	want_reply: bool = true,
) -> (written: int, err: Error) {
	payload: [2048]u8 = {}
	w: Wire_Writer
	writer_init(&w, payload[:])
	if writer_u8(&w, SSH_MSG_GLOBAL_REQUEST) != .None ||
		writer_string_str(&w, "tcpip-forward") != .None ||
		writer_bool(&w, want_reply) != .None ||
		writer_string_str(&w, address) != .None ||
		writer_u32(&w, port) != .None {
		return 0, .Output_Too_Small
	}
	return transport_write_packet(t, send_buf, payload[:writer_len(&w)])
}

// global_request_cancel_tcpip_forward writes a "cancel-tcpip-forward" request.
@(require_results)
global_request_cancel_tcpip_forward :: proc(
	t: ^Transport,
	send_buf: []u8,
	address: string,
	port: u32,
	want_reply: bool = true,
) -> (written: int, err: Error) {
	payload: [2048]u8 = {}
	w: Wire_Writer
	writer_init(&w, payload[:])
	if writer_u8(&w, SSH_MSG_GLOBAL_REQUEST) != .None ||
		writer_string_str(&w, "cancel-tcpip-forward") != .None ||
		writer_bool(&w, want_reply) != .None ||
		writer_string_str(&w, address) != .None ||
		writer_u32(&w, port) != .None {
		return 0, .Output_Too_Small
	}
	return transport_write_packet(t, send_buf, payload[:writer_len(&w)])
}
