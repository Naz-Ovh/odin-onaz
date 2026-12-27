// An HTTP/1.1 client for one event loop. It keeps connections and passes answers on in pieces.
package upstream

import "core:mem"
import "core:net"
import "core:time"
import "onaz:net/http/parse"
import "onaz:net/loop"

Error :: enum {
	None,
	Invalid, // A part of the request is refused, or a call is used wrongly.
	Bad_Target, // The target text is not understood.
	Unsupported_Scheme, // `https` needs TLS, which the loop does not have yet.
	Resolve_Failed, // The host name has no address.
	Connect_Failed, // The target refused or could not be reached.
	Connect_Timeout, // No connection in time. Waiting for a free connection counts.
	Answer_Timeout, // The target went silent for too long.
	Closed, // The connection ended before the answer was complete, or the client was destroyed.
	Bad_Answer, // The answer is not valid HTTP/1.x or its framing is broken.
	Too_Many_Connections, // The limit is reached and too many exchanges already wait.
	Aborted, // The exchange takes no more body (it was aborted or the target answered first).
	Out_Of_Memory,
	Too_Large, // A body piece is too big for the queue of the connection.
}

// Options sets limits. Zero takes the default. A negative number turns a limit off
// (for `max_idle` and `max_waiting`: none at all).
Options :: struct {
	connect_timeout_ms: int, // Default 5000. From start until the request is on a connection.
	answer_timeout_ms:  int, // Default 30000. Longest silence while the target owes bytes.
	idle_seconds:       int, // Default 30. A kept connection is closed after this time, up to 4 s later.
	max_idle:           int, // Default 16, for each target.
	max_connections:    int, // Default 256, for each target.
	max_head_bytes:     int, // Default 65536. The longest answer head.
	max_waiting:        int, // Default 1024, for each target. Exchanges that wait for a connection.
}

DEFAULT_CONNECT_MS :: 5000
DEFAULT_ANSWER_MS :: 30000
DEFAULT_IDLE_SECONDS :: 30
DEFAULT_MAX_IDLE :: 16
DEFAULT_MAX_CONNECTIONS :: 256
DEFAULT_MAX_HEAD :: 64 * 1024
DEFAULT_MAX_WAITING :: 1024

// How long a target that failed to connect is left out, in milliseconds.
DOWN_MS :: 5000

// The most one connection queues for a slow target, and the largest piece for send_body.
QUEUE_CAP :: 4 << 20
MAX_PIECE :: 1 << 20

@(private)
STACK_HEAD :: 4096

// Phase is the life of an exchange. The zero value is not running.
@(private)
Phase :: enum u8 {
	Idle, // Not started, or ended.
	Waiting, // In the queue of a target.
	Connecting,
	Sending, // On a connection; the request is not complete.
	Answering, // The request is complete; the answer is coming.
	Failed, // Ended with an error; on_end waits in the deferred queue.
}

@(private)
Req_Mode :: enum u8 {
	None,
	Length,
	Chunked,
}

@(private)
Framing :: enum u8 {
	None, // No body: HEAD, 204, 304.
	Length,
	Chunked,
	Until_Close,
}

@(private)
Flag :: enum u16 {
	Auto_Target, // The client chose the target and may choose another.
	Reused, // The connection was kept from an earlier exchange.
	Retried, // A kept connection was replaced once already.
	Fresh, // Open a new connection; do not take a kept one.
	Sent_Any, // The head went to the kernel.
	Body_Started, // send_body was called.
	Req_Done, // The whole request is sent.
	Got_Bytes, // A byte of the answer arrived.
	Answered, // The final answer head was delivered.
	Early, // The answer came before the request was complete.
	Blocked, // send_body told the caller to wait for on_writable.
	Paused,
	Keep_Alive, // The answer allows the connection to be used again.
	Head_Method,
	Pending_Last, // The buffered piece is the last one.
	Writable_Due, // on_writable is due from the deferred queue.
	Host_Given, // The caller gave a Host header.
	Has_Connection, // The caller gave a Connection header: its names are dropped too.
}

// Exchange is one request and its answer. The caller owns it and keeps it at one address from
// start until on_end has run (or abort has returned). The callbacks run on the loop thread.
// Every callback may call abort, start or client_destroy. After on_end the exchange may be reused.
Exchange :: struct {
	method, path: string, // The path with its query is passed on byte for byte.
	headers:      []parse.Header,
	body_bytes:   Maybe(u64), // nil with has_body: the body is sent in chunks.
	has_body:     bool,
	// The answer head. Its strings stay valid until on_head_done runs, or until on_end
	// runs when the answer ends in the same read; after that read they may be gone.
	// Called once.
	on_head:      proc(x: ^Exchange, status: int, reason: string, headers: []parse.Header),
	// The read that brought the head ends and the answer is not finished: send the head
	// on now (its strings are still valid here) or copy it. Called once, only in that
	// case, after on_body of that read when one ran.
	on_head_done: proc(x: ^Exchange),
	// A piece of the decoded answer body. It lives only until the callback returns.
	on_body:      proc(x: ^Exchange, data: []u8),
	// Exactly once, last. Not called after abort.
	on_end:       proc(x: ^Exchange, err: Error),
	// More body may be sent. Called once after each send_body that returned sent_all == false.
	on_writable:  proc(x: ^Exchange),
	data:         rawptr,
	// The fields below belong to the client. Never write them.
	client:       ^Client,
	socket:       loop.Socket,
	timer:        loop.Timer,
	all_next, all_prev, q_next, q_prev: ^Exchange,
	pending:      []u8, // Body taken before the connection was ready.
	head_buf:     []u8, // A partial answer head. Its used length is head_len.
	head_len:     int,
	dec:          parse.Chunked_Decoder,
	left:         u64, // Bytes left of the answer body, or of the request body.
	req_left:     u64,
	head_size:    u32, // An upper bound for the request head.
	status:        u16,
	// body_finished is true during on_body when that piece ends the whole answer body.
	body_finished: bool,
	target:        u16,
	attempts:      u8,
	err:           Error,
	phase:        Phase,
	req_mode:     Req_Mode,
	framing:      Framing,
	flags:        bit_set[Flag; u32],
}

// Conn_State is the state of one connection of the client.
@(private)
Conn_State :: enum u8 {
	Dead, // Closed by us or gone. Zero, so that a fresh record is never alive.
	Connecting,
	Idle,
	Busy,
}

// CONN_EXT_BYTES is what each connection takes of the extension of its loop socket.
CONN_EXT_BYTES :: size_of(Conn)

// Conn lives in the extension of the loop socket. It is 32 bytes (27 used; the loop rounds extensions to 16).
@(private)
Conn :: struct {
	client:   ^Client,
	x:        ^Exchange,
	idle_pos: u32, // The place in Target.idle while idle.
	serial:   u32, // Counts the exchanges of this connection, to tell a reused one.
	target:   u16,
	state:    Conn_State,
}

@(private)
Target :: struct {
	endpoint:   net.Endpoint,
	path:       string, // The path of a Unix socket, else empty.
	host:       string, // The Host header that the client writes by default.
	idle:       [dynamic]loop.Socket, // Kept connections, the newest last.
	wait_head, wait_tail: ^Exchange,
	waiting:    int,
	conns:      int, // Sockets of this target: connecting, idle and busy.
	open:       int, // Exchanges that run or wait on this target.
	down_until: time.Tick,
	down:       bool,
	unix:       bool,
}

// Life is a small block on the heap that outlives the client. It counts the callbacks that
// are running. client_destroy marks it, so the code below a callback knows the client is
// gone and touches nothing. The last callback to return frees it.
@(private)
Life :: struct {
	depth:     int,
	destroyed: bool,
	allocator: mem.Allocator,
}

// Client keeps the connections to its targets. One client for each loop; owner thread only.
// Keep it at one address from client_init to client_destroy. The loop needs `ext_capacity`
// of at least 32 bytes. Destroy the client before the loop.
Client :: struct {
	lp:           ^loop.Loop,
	allocator:    mem.Allocator,
	options:      Options,
	ctx:          loop.Context,
	targets:      []Target,
	active:       ^Exchange, // Every exchange that runs, waits or is deferred.
	deferred_head, deferred_tail: ^Exchange,
	flush:        loop.Timer,
	scratch:      []u8, // For request heads that do not fit on the stack.
	life:         ^Life,
	rr:           int, // Where the next choice of target starts.
	down_count:   int,
	writing:      int, // Calls to loop.write that are running.
	idle_ticks:   int, // idle_seconds for loop.timeout, 0 if the time is in minutes.
	idle_minutes: int,
	closing:      bool,
	pumping:      bool, // pump is running; a nested call would only repeat its work.
}

// Stats counts what a client holds right now.
Stats :: struct {
	connections: int, // Open sockets, also those that connect.
	idle:        int,
	waiting:     int,
	active:      int, // Exchanges that run, wait or end later.
}
