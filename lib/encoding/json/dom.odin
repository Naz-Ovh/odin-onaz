// Flat DOM typed getters and pre-order tape iterators over Document.
package onaz_json

// node_valid reports whether id addresses a real node (sentinel 0 is invalid).
@(require_results)
node_valid :: #force_inline proc "contextless" (doc: ^Document, id: Node_Id) -> bool {
	if doc == nil || id == NO_NODE {
		return false
	}
	return u64(id) < u64(len(doc.nodes))
}

// node_kind returns the Kind of id, or .Null when id is invalid.
@(require_results)
node_kind :: #force_inline proc "contextless" (doc: ^Document, id: Node_Id) -> Kind {
	if !node_valid(doc, id) {
		return .Null
	}
	return node_tag_kind(doc.nodes[int(id)].tag)
}

// node_len returns string bytes or container element/pair count, 0 if invalid.
@(require_results)
node_len :: #force_inline proc "contextless" (doc: ^Document, id: Node_Id) -> int {
	if !node_valid(doc, id) {
		return 0
	}
	return int(node_tag_len(doc.nodes[int(id)].tag))
}

// node_as_bool extracts a Bool payload.
@(require_results)
node_as_bool :: #force_inline proc "contextless" (doc: ^Document, id: Node_Id) -> (bool, bool) {
	if !node_valid(doc, id) {
		return false, false
	}
	n := doc.nodes[int(id)]
	if node_tag_kind(n.tag) != .Bool {
		return false, false
	}
	return n.payload != 0, true
}

// node_as_i64 extracts an Int payload.
@(require_results)
node_as_i64 :: #force_inline proc "contextless" (doc: ^Document, id: Node_Id) -> (i64, bool) {
	if !node_valid(doc, id) {
		return 0, false
	}
	n := doc.nodes[int(id)]
	if node_tag_kind(n.tag) != .Int {
		return 0, false
	}
	return i64(n.payload), true
}

// node_as_u64 extracts Uint payloads and non-negative Int payloads.
@(require_results)
node_as_u64 :: #force_inline proc "contextless" (doc: ^Document, id: Node_Id) -> (u64, bool) {
	if !node_valid(doc, id) {
		return 0, false
	}
	n := doc.nodes[int(id)]
	switch node_tag_kind(n.tag) {
	case .Uint:
		return n.payload, true
	case .Int:
		v := i64(n.payload)
		if v < 0 {
			return 0, false
		}
		return u64(v), true
	case .Null, .Bool, .Float, .String, .Array, .Object:
		return 0, false
	}
	return 0, false
}

// node_as_f64 extracts Float, Int, or Uint payloads as f64.
@(require_results)
node_as_f64 :: #force_inline proc "contextless" (doc: ^Document, id: Node_Id) -> (f64, bool) {
	if !node_valid(doc, id) {
		return 0, false
	}
	n := doc.nodes[int(id)]
	switch node_tag_kind(n.tag) {
	case .Float:
		return transmute(f64)n.payload, true
	case .Int:
		return f64(i64(n.payload)), true
	case .Uint:
		return f64(n.payload), true
	case .Null, .Bool, .String, .Array, .Object:
		return 0, false
	}
	return 0, false
}

// node_as_string extracts a String payload from doc.src or doc.unescaped.
@(require_results)
node_as_string :: #force_inline proc "contextless" (doc: ^Document, id: Node_Id) -> (string, bool) {
	if !node_valid(doc, id) {
		return "", false
	}
	n := doc.nodes[int(id)]
	if node_tag_kind(n.tag) != .String {
		return "", false
	}
	length := u64(node_tag_len(n.tag))
	off := n.payload
	if (node_tag_flags(n.tag) & NODE_FLAG_ESCAPED) != 0 {
		total := u64(len(doc.unescaped))
		if off > total || length > total - off {
			return "", false
		}
		start := int(off)
		return string(doc.unescaped[start:start + int(length)]), true
	}
	total := u64(len(doc.src))
	if off > total || length > total - off {
		return "", false
	}
	start := int(off)
	return doc.src[start:start + int(length)], true
}

// node_next_id returns the pre-order id immediately after id and its subtree.
@(require_results)
node_next_id :: #force_inline proc "contextless" (doc: ^Document, id: Node_Id) -> Node_Id {
	if !node_valid(doc, id) {
		return NO_NODE
	}
	n := doc.nodes[int(id)]
	switch node_tag_kind(n.tag) {
	case .Array, .Object:
		if n.payload > u64(max(u32)) {
			return NO_NODE
		}
		return Node_Id(u32(n.payload))
	case .Null, .Bool, .Int, .Uint, .Float, .String:
		return Node_Id(u32(id) + 1)
	}
	return NO_NODE
}

// Array_Iter walks array elements sequentially inside a container subtree.
Array_Iter :: struct {
	doc:       ^Document,
	cur:       Node_Id,
	end:       Node_Id,
	remaining: u32,
}

// Object_Iter walks object key/value pairs sequentially inside a container subtree.
Object_Iter :: struct {
	doc:       ^Document,
	cur:       Node_Id,
	end:       Node_Id,
	remaining: u32,
}

// array_iter initializes an iterator over the array arr_id.
@(require_results)
array_iter :: #force_inline proc "contextless" (doc: ^Document, arr_id: Node_Id) -> Array_Iter {
	it := Array_Iter{doc = doc}
	if !node_valid(doc, arr_id) {
		return it
	}
	n := doc.nodes[int(arr_id)]
	if node_tag_kind(n.tag) != .Array {
		return it
	}
	if n.payload > u64(len(doc.nodes)) || Node_Id(n.payload) <= arr_id {
		return it
	}
	it.end = Node_Id(n.payload)
	it.cur = Node_Id(u32(arr_id) + 1)
	it.remaining = node_tag_len(n.tag)
	return it
}

// array_iter_next yields the next array element id and advances the iterator.
@(require_results)
array_iter_next :: #force_inline proc "contextless" (it: ^Array_Iter) -> (val_id: Node_Id, ok: bool) {
	if it.remaining == 0 || it.cur >= it.end || !node_valid(it.doc, it.cur) {
		it.remaining = 0
		return NO_NODE, false
	}
	val_id = it.cur
	it.remaining -= 1
	it.cur = node_next_id(it.doc, val_id)
	return val_id, true
}

// array_at returns the element id at zero-based index in arr_id.
@(require_results)
array_at :: proc "contextless" (doc: ^Document, arr_id: Node_Id, index: int) -> (Node_Id, bool) {
	if index < 0 {
		return NO_NODE, false
	}
	it := array_iter(doc, arr_id)
	if u64(index) >= u64(it.remaining) {
		return NO_NODE, false
	}
	for _ in 0 ..< index {
		if _, ok := array_iter_next(&it); !ok {
			return NO_NODE, false
		}
	}
	return array_iter_next(&it)
}

// object_iter initializes an iterator over the object obj_id's pairs.
@(require_results)
object_iter :: #force_inline proc "contextless" (doc: ^Document, obj_id: Node_Id) -> Object_Iter {
	it := Object_Iter{doc = doc}
	if !node_valid(doc, obj_id) {
		return it
	}
	n := doc.nodes[int(obj_id)]
	if node_tag_kind(n.tag) != .Object {
		return it
	}
	if n.payload > u64(len(doc.nodes)) || Node_Id(n.payload) <= obj_id {
		return it
	}
	it.end = Node_Id(n.payload)
	it.cur = Node_Id(u32(obj_id) + 1)
	it.remaining = node_tag_len(n.tag)
	return it
}

// object_iter_next yields the next key and value id, then advances.
@(require_results)
object_iter_next :: #force_inline proc "contextless" (it: ^Object_Iter) -> (key: string, val_id: Node_Id, ok: bool) {
	if it.remaining == 0 || it.cur >= it.end {
		it.remaining = 0
		return "", NO_NODE, false
	}
	key_id := it.cur
	if u32(key_id) + 1 >= u32(it.end) {
		it.remaining = 0
		return "", NO_NODE, false
	}
	next_key := Node_Id(u32(key_id) + 1)
	ks, kok := node_as_string(it.doc, key_id)
	if !kok {
		it.remaining = 0
		return "", NO_NODE, false
	}
	it.cur = node_next_id(it.doc, next_key)
	it.remaining -= 1
	return ks, next_key, true
}

// object_get finds key in the object obj_id, checking key length first.
@(require_results)
object_get :: proc "contextless" (doc: ^Document, obj_id: Node_Id, key: string) -> (Node_Id, bool) {
	if !node_valid(doc, obj_id) {
		return NO_NODE, false
	}
	n := doc.nodes[int(obj_id)]
	if node_tag_kind(n.tag) != .Object {
		return NO_NODE, false
	}
	if n.payload > u64(len(doc.nodes)) || Node_Id(n.payload) <= obj_id {
		return NO_NODE, false
	}
	end := Node_Id(n.payload)
	count := node_tag_len(n.tag)
	cur := Node_Id(u32(obj_id) + 1)
	key_len := len(key)
	for count > 0 {
		if cur >= end || u32(cur) + 1 >= u32(end) {
			return NO_NODE, false
		}
		key_id := cur
		val_id := Node_Id(u32(key_id) + 1)
		kn := doc.nodes[int(key_id)]
		if node_tag_kind(kn.tag) == .String && int(node_tag_len(kn.tag)) == key_len {
			ks, kok := node_as_string(doc, key_id)
			if kok && ks == key {
				return val_id, true
			}
		}
		cur = node_next_id(doc, val_id)
		count -= 1
	}
	return NO_NODE, false
}
