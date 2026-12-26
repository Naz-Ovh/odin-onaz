// Duplicate object-key detection over a parsed flat Document.
package njson

import "base:runtime"

@(private)
DUP_KEY_SMALL_LIMIT :: 32

@(private, require_results)
dup_node_end :: #force_inline proc(doc: ^Document, id: u32) -> u32 {
	n := doc.nodes[id]
	#partial switch node_tag_kind(n.tag) {
	case .Array, .Object:
		return u32(n.payload)
	}
	return id + 1
}

@(private, require_results)
dup_key_string :: #force_inline proc(doc: ^Document, id: u32) -> string {
	n := doc.nodes[id]
	length := int(node_tag_len(n.tag))
	off := int(n.payload)
	if (node_tag_flags(n.tag) & NODE_FLAG_ESCAPED) != 0 {
		return string(doc.unescaped[off:off + length])
	}
	return doc.src[off:off + length]
}

// dup_object_small compares every key pair of one object without allocating.
@(private, require_results)
dup_object_small :: proc(doc: ^Document, object: u32, count: int) -> bool {
	keys: [DUP_KEY_SMALL_LIMIT]string = ---
	cur := object + 1
	for i in 0 ..< count {
		key := dup_key_string(doc, cur)
		for prev in keys[:i] {
			if len(prev) == len(key) && prev == key {
				return true
			}
		}
		keys[i] = key
		cur = dup_node_end(doc, cur + 1)
	}
	return false
}

// dup_object_large finds a repeated key of one object with a temporary map.
@(private, require_results)
dup_object_large :: proc(doc: ^Document, object: u32, count: int, allocator: runtime.Allocator) -> (found: bool, err: Error) {
	seen, aerr := make(map[string]struct{}, count, allocator)
	if aerr != nil {
		return false, make_error(transmute([]u8)doc.src, 0, .No_Mem, "out of memory")
	}
	defer delete(seen)
	cur := object + 1
	for _ in 0 ..< count {
		key := dup_key_string(doc, cur)
		if key in seen {
			return true, Error{}
		}
		seen[key] = {}
		cur = dup_node_end(doc, cur + 1)
	}
	return false, Error{}
}

// document_has_duplicate_key reports whether any object in doc repeats a decoded key.
// It visits the flat node tape once, so nesting depth costs no stack.
@(require_results)
document_has_duplicate_key :: proc(doc: ^Document, allocator := context.allocator) -> (found: bool, err: Error) {
	if doc == nil || !node_valid(doc, doc.root) {
		return false, Error{}
	}
	alloc := allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	root := u32(doc.root)
	for id in root ..< dup_node_end(doc, root) {
		n := doc.nodes[id]
		if node_tag_kind(n.tag) != .Object {
			continue
		}
		count := int(node_tag_len(n.tag))
		if count < 2 {
			continue
		}
		if count <= DUP_KEY_SMALL_LIMIT {
			if dup_object_small(doc, id, count) {
				return true, Error{}
			}
		} else if dup, derr := dup_object_large(doc, id, count, alloc); dup || derr.code != .None {
			return dup, derr
		}
	}
	return false, Error{}
}
