package request

import "core:mem"

// A request value lets a middleware hand data to the handler by type. There is one value for each
// type and request. It lives in the request arena, so it is gone when the response is sent, and a
// request that never calls set_value pays only for the one pointer in Ctx.

// value_slot adds a node for id at the head of the list and returns it with room for size bytes,
// or false when a node for id exists or the arena has no memory.
@(private)
value_slot :: proc(head: ^^Value_Node, arena: mem.Allocator, id: typeid, size, align: int) -> (data: rawptr, ok: bool) {
	for node := head^; node != nil; node = node.next {
		if node.id == id {
			return nil, false
		}
	}
	node, nerr := new(Value_Node, arena)
	if nerr != nil {
		return nil, false
	}
	if size > 0 {
		derr: mem.Allocator_Error
		if data, derr = mem.alloc(size, align, arena); derr != nil {
			free(node, arena)
			return nil, false
		}
	}
	node.id = id
	node.data = data
	node.next = head^
	head^ = node
	return data, true
}

// value_find returns the data of the node for id, and whether there is one.
@(private)
value_find :: proc "contextless" (head: ^Value_Node, id: typeid) -> (data: rawptr, ok: bool) {
	for node := head; node != nil; node = node.next {
		if node.id == id {
			return node.data, true
		}
	}
	return nil, false
}

// set_value stores a copy of value for this request, under its type. One value per type.
// Fails: false for a nil request, a value of the type already set (the first stays), or no arena memory.
// Memory: the copy lives in the request arena until the answer is sent. value itself is copied.
// See: value
set_value :: proc(r: ^Request, value: $T) -> bool {
	if r == nil {
		return false
	}
	data, ok := value_slot(&r._values, r.arena, typeid_of(T), size_of(T), align_of(T))
	when size_of(T) > 0 {
		if ok {
			(^T)(data)^ = value
		}
	}
	return ok
}

// value returns the value of type T that set_value stored for this request, or false if none.
// Memory: a copy of the stored value. It lives until the answer is sent.
// See: set_value
value :: proc(r: ^Request, $T: typeid) -> (result: T, ok: bool) {
	if r == nil {
		return {}, false
	}
	data: rawptr
	if data, ok = value_find(r._values, T); ok && data != nil {
		result = (^T)(data)^
	}
	return result, ok
}
