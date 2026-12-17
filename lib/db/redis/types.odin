// Sans-I/O RESP2/RESP3 value model, reply helpers and owned reply storage.
package redis

import "core:mem"

// Error is the result of every fallible protocol, pool or driver operation.
Error :: enum u8 {
	None,
	Need_More,
	Protocol_Error,
	Server_Error,
	Nil_Reply,
	Wrong_Type,
	Limit_Exceeded,
	Invalid_Argument,
	Io_Error,
	Closed,
	Timeout,
	Out_Of_Memory,
	Auth_Failed,
}

// Value_Kind identifies one RESP2 or RESP3 node type.
Value_Kind :: enum u8 {
	Nil,
	Simple_String,
	Simple_Error,
	Integer,
	Bulk_String,
	Bulk_Error,
	Verbatim_String,
	Boolean,
	Double,
	Big_Number,
	Array,
	Map,
	Set,
	Push,
	Attribute,
}

// Node is one tape entry; str_val borrows the input buffer and child ranges
// index the flat tape in reply.nodes.
Node :: struct {
	kind:        Value_Kind,
	str_val:     string,
	int_val:     i64,
	float_val:   f64,
	bool_val:    bool,
	child_start: u32,
	child_count: u32,
}

// Reply borrows its flat node tape; the tape is valid until the next parse.
Reply :: struct {
	nodes: []Node,
	root:  u32,
}

// Limits bounds parser recursion and allocation; zero fields select defaults.
Limits :: struct {
	max_depth:    int,
	max_nodes:    int,
	max_bulk_len: int,
	max_agg_len:  int,
}

// DEFAULT_LIMITS matches Redis's 512 MiB bulk cap with safe recursion limits.
DEFAULT_LIMITS :: Limits{
	max_depth    = 128,
	max_nodes    = 1_000_000,
	max_bulk_len = 512 * 1024 * 1024,
	max_agg_len  = 1_000_000,
}

// Owned_Reply owns both the node tape and the copied wire bytes.
Owned_Reply :: struct {
	reply:     Reply,
	nodes:     []Node,
	data:      []u8,
	allocator: mem.Allocator,
}

@(private, require_results)
_limits_effective :: #force_inline proc(lim: Limits) -> Limits {
	out := lim
	if out.max_depth <= 0 { out.max_depth = DEFAULT_LIMITS.max_depth }
	if out.max_nodes <= 0 { out.max_nodes = DEFAULT_LIMITS.max_nodes }
	if out.max_bulk_len <= 0 { out.max_bulk_len = DEFAULT_LIMITS.max_bulk_len }
	if out.max_agg_len <= 0 { out.max_agg_len = DEFAULT_LIMITS.max_agg_len }
	return out
}

// reply_root returns the root node of a parsed reply.
@(require_results)
reply_root :: proc(r: Reply) -> (node: Node, ok: bool) {
	if int(r.root) >= len(r.nodes) {
		return {}, false
	}
	return r.nodes[r.root], true
}

// reply_len returns the direct child count of an aggregate node.
@(require_results)
reply_len :: proc(r: Reply, node: Node) -> int {
	start := int(node.child_start)
	count := int(node.child_count)
	if start > len(r.nodes) || count > len(r.nodes) - start { return 0 }
	return count
}

// reply_child returns direct child idx of an aggregate node.
@(require_results)
reply_child :: proc(r: Reply, node: Node, idx: int) -> (child: Node, ok: bool) {
	start := int(node.child_start)
	count := int(node.child_count)
	if idx < 0 || idx >= count || start > len(r.nodes) || count > len(r.nodes) - start {
		return {}, false
	}
	return r.nodes[start + idx], true
}

// reply_string returns the string of a string-like root or Nil_Reply for nil.
@(require_results)
reply_string :: proc(r: Reply) -> (value: string, err: Error) {
	node, ok := reply_root(r)
	if !ok { return "", .Protocol_Error }
	switch node.kind {
	case .Simple_String, .Bulk_String, .Verbatim_String, .Big_Number:
		return node.str_val, .None
	case .Nil:
		return "", .Nil_Reply
	case .Simple_Error, .Bulk_Error:
		return "", .Server_Error
	case .Integer, .Boolean, .Double, .Array, .Map, .Set, .Push, .Attribute:
		return "", .Wrong_Type
	}
	return "", .Wrong_Type
}

// reply_integer returns the integer of an integer root.
@(require_results)
reply_integer :: proc(r: Reply) -> (value: i64, err: Error) {
	node, ok := reply_root(r)
	if !ok { return 0, .Protocol_Error }
	switch node.kind {
	case .Integer:
		return node.int_val, .None
	case .Nil:
		return 0, .Nil_Reply
	case .Simple_Error, .Bulk_Error:
		return 0, .Server_Error
	case .Simple_String, .Bulk_String, .Verbatim_String, .Big_Number, .Boolean, .Double,
	     .Array, .Map, .Set, .Push, .Attribute:
		return 0, .Wrong_Type
	}
	return 0, .Wrong_Type
}

// reply_status_error maps a status or error root to None, Server_Error or Wrong_Type.
@(require_results)
reply_status_error :: proc(r: Reply) -> Error {
	node, ok := reply_root(r)
	if !ok { return .Protocol_Error }
	switch node.kind {
	case .Simple_String, .Bulk_String:
		return .None
	case .Simple_Error, .Bulk_Error:
		return .Server_Error
	case .Nil:
		return .Nil_Reply
	case .Integer, .Verbatim_String, .Boolean, .Double, .Big_Number, .Array, .Map, .Set,
	     .Push, .Attribute:
		return .Wrong_Type
	}
	return .Wrong_Type
}

@(private, require_results)
_reply_alloc :: proc(allocator: mem.Allocator) -> mem.Allocator {
	if allocator.procedure != nil { return allocator }
	return context.allocator
}

// reply_clone copies a parsed reply and its wire bytes into allocator memory.
// Node strings are rebased from wire's storage to the copied buffer.
@(require_results)
reply_clone :: proc(src: Reply, wire: []u8, allocator := context.allocator) -> (out: Owned_Reply, err: Error) {
	alloc := _reply_alloc(allocator)
	if len(src.nodes) == 0 {
		return {}, .Protocol_Error
	}
	nodes, nalloc_err := make([]Node, len(src.nodes), alloc)
	if nalloc_err != nil {
		return {}, .Out_Of_Memory
	}
	data: []u8 = nil
	if len(wire) > 0 {
		d, dalloc_err := make([]u8, len(wire), alloc)
		if dalloc_err != nil {
			delete(nodes, alloc)
			return {}, .Out_Of_Memory
		}
		copy(d, wire)
		data = d
	}
	copy(nodes, src.nodes)
	base := uintptr(raw_data(wire))
	for &node in nodes {
		n := len(node.str_val)
		if n == 0 { continue }
		ptr := uintptr(raw_data(node.str_val))
		if base == 0 || ptr < base || ptr - base > uintptr(len(wire)) ||
		   u64(n) > u64(len(wire)) - u64(ptr - base) {
			delete(nodes, alloc)
			delete(data, alloc)
			return {}, .Protocol_Error
		}
		off := int(ptr - base)
		node.str_val = transmute(string)data[off:off + n]
	}
	out = Owned_Reply{
		reply     = Reply{nodes = nodes, root = src.root},
		nodes     = nodes,
		data      = data,
		allocator = alloc,
	}
	return out, .None
}

// reply_destroy frees the node tape and copied wire bytes of an owned reply.
reply_destroy :: proc(r: ^Owned_Reply) {
	if r == nil { return }
	alloc := _reply_alloc(r.allocator)
	if raw_data(r.nodes) != nil { delete(r.nodes, alloc) }
	if raw_data(r.data) != nil { delete(r.data, alloc) }
	r^ = {}
}

// replies_destroy frees a pipeline result slice and every owned reply in it.
replies_destroy :: proc(replies: []Owned_Reply) {
	if len(replies) == 0 { return }
	alloc := _reply_alloc(replies[0].allocator)
	for &r in replies { reply_destroy(&r) }
	delete(replies, alloc)
}
