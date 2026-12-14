// Map decoding helpers for YAML unmarshal: integer/string key conversion,
// per-entry scratch decoding, and map reservation/insertion.
package yaml

import "base:runtime"
import "core:mem"
import "core:strconv"
import "core:strings"
import "onaz:encoding/codec"

@(private, require_results)
mar_scan_int_decimal :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	i := 0
	if s[i] == '+' || s[i] == '-' {
		i += 1
		if i >= len(s) {
			return false
		}
	}
	if !is_digit(s[i]) {
		return false
	}
	for i < len(s) && is_digit(s[i]) {
		i += 1
	}
	return i == len(s)
}

@(private, require_results)
mar_parse_int_map_key :: proc(
	u: ^Mar_Unmarshal_Ctx,
	key_node: Node_Id,
	kstr: string,
	iti: ^runtime.Type_Info_Integer,
	size: int,
	dst_buf: rawptr,
) -> Unmarshal_Error {
	if iti.signed {
		iv, ok := strconv.parse_i64_of_base(kstr, 10)
		if !ok {
			if mar_scan_int_decimal(kstr) {
				return mar_make_err(u, key_node, .Integer_Overflow, "signed integer map key out of range", kstr)
			}
			return mar_make_err(u, key_node, .Type_Mismatch, "invalid signed integer map key", kstr)
		}
		if ik := codec.write_int_checked(dst_buf, iti, size, iv, 0, false); ik != .None {
			return mar_make_err(u, key_node, ik, "integer map key out of range", kstr)
		}
		return {}
	}
	uv, ok := strconv.parse_u64_of_base(kstr, 10)
	if !ok {
		if mar_scan_int_decimal(kstr) {
			return mar_make_err(u, key_node, .Integer_Overflow, "unsigned integer map key out of range", kstr)
		}
		return mar_make_err(u, key_node, .Type_Mismatch, "invalid unsigned integer map key", kstr)
	}
	if ik := codec.write_int_checked(dst_buf, iti, size, 0, uv, true); ik != .None {
		return mar_make_err(u, key_node, ik, "unsigned integer map key out of range", kstr)
	}
	return {}
}

@(private, require_results)
mar_unmarshal_map_entry :: proc(
	u: ^Mar_Unmarshal_Ctx,
	raw_map: ^mem.Raw_Map,
	tmi: ^runtime.Type_Info_Map,
	entry: Node_Id,
	key_str: string,
	is_int_key, is_cstr: bool,
	var_int: ^runtime.Type_Info_Integer,
	ksize: int,
	elem_ptr, zero_ptr: rawptr,
) -> Unmarshal_Error {
	key_storage: u128
	key_clone: string
	key_cstr: cstring
	kptr: rawptr
	if is_int_key {
		if kerr := mar_parse_int_map_key(u, entry, key_str, var_int, ksize, &key_storage); kerr.kind != .None {
			return kerr
		}
		kptr = &key_storage
	} else {
		kc, cerr := strings.clone(key_str, u.alloc)
		if cerr != nil {
			return mar_make_err(u, entry, .Out_Of_Memory, "out of memory cloning map key")
		}
		key_clone = kc
		kptr = &key_clone
		if is_cstr {
			key_cstr = cstring(raw_data(key_clone))
			kptr = &key_cstr
		}
	}

	if tmi.value.size > 0 {
		mem.zero(elem_ptr, tmi.value.size)
	}
	codec.path_push_key(&u.path, key_str)
	err := mar_unmarshal_node(u, entry, any{elem_ptr, tmi.value.id})
	codec.path_pop(&u.path)
	if err.kind != .None {
		if !is_int_key {
			delete(key_clone, u.alloc)
		}
		return err
	}

	_, vptr, _, merr := runtime.__dynamic_map_entry(raw_map, tmi.map_info, kptr, zero_ptr)
	if merr != nil {
		if !is_int_key {
			delete(key_clone, u.alloc)
		}
		return mar_make_err(u, entry, .Out_Of_Memory, "out of memory inserting map entry")
	}
	if tmi.value.size > 0 {
		mem.copy(vptr, elem_ptr, tmi.value.size)
	}
	return {}
}

@(private, require_results)
mar_unmarshal_map :: proc(
	u: ^Mar_Unmarshal_Ctx,
	node: Node_Id,
	dst: any,
	tmi: ^runtime.Type_Info_Map,
) -> Unmarshal_Error {
	map_node := node_ptr(u.tree, node)
	if map_node.kind != .Map {
		return mar_make_err(u, node, .Type_Mismatch, "expected YAML mapping for map")
	}
	kbase := runtime.type_info_base(tmi.key)
	is_int_key := false
	is_cstr := false
	var_int: ^runtime.Type_Info_Integer
	#partial switch kv in kbase.variant {
	case ^runtime.Type_Info_String:
		if kv.encoding != .UTF_8 {
			return mar_make_err(u, node, .Unsupported_Type, "only UTF-8 string or integer map keys are supported")
		}
		is_cstr = kv.is_cstring
	case ^runtime.Type_Info_Integer:
		is_int_key = true
		var_int = kv
	case:
		return mar_make_err(u, node, .Unsupported_Type, "only UTF-8 string or integer map keys are supported")
	}

	raw_map := (^mem.Raw_Map)(dst.data)
	if raw_map.allocator.procedure == nil {
		raw_map.allocator = u.alloc
	}
	entry_count := mar_child_count(u.tree, node)
	if entry_count == 0 {
		return {}
	}
	cap_need := uintptr((entry_count * 100 + runtime.MAP_LOAD_FACTOR - 1) / runtime.MAP_LOAD_FACTOR)
	if rerr := runtime.map_reserve_dynamic(raw_map, tmi.map_info, cap_need); rerr != nil {
		return mar_make_err(u, node, .Out_Of_Memory, "out of memory reserving map")
	}

	val_size := tmi.value.size
	val_align := max(tmi.value.align, 1)
	stack_elem, stack_zero: [64]u64
	heap_elem, heap_zero: []u8
	defer {
		if len(heap_elem) > 0 {
			delete(heap_elem, u.alloc)
		}
		if len(heap_zero) > 0 {
			delete(heap_zero, u.alloc)
		}
	}
	elem_ptr := rawptr(&stack_elem)
	zero_ptr := rawptr(&stack_zero)
	if val_size > size_of(stack_elem) || val_align > align_of(u64) {
		eb, aerr1 := mem.alloc_bytes(val_size, val_align, u.alloc)
		zb, aerr2 := mem.alloc_bytes(val_size, val_align, u.alloc)
		if aerr1 != nil || aerr2 != nil {
			delete(eb, u.alloc)
			delete(zb, u.alloc)
			return mar_make_err(u, node, .Out_Of_Memory, "out of memory allocating map scratch")
		}
		heap_elem, heap_zero = eb, zb
		elem_ptr, zero_ptr = raw_data(heap_elem), raw_data(heap_zero)
	}

	entry := map_node.first_child
	for entry != NO_NODE {
		ep := node_ptr(u.tree, entry)
		next := ep.next_sibling
		if mar_key_is_complex_node(ep) {
			return mar_make_err(u, entry, .Type_Mismatch, "expected scalar map key")
		}
		kstr := ep.key
		err := mar_unmarshal_map_entry(
			u,
			raw_map,
			tmi,
			entry,
			kstr,
			is_int_key,
			is_cstr,
			var_int,
			kbase.size,
			elem_ptr,
			zero_ptr,
		)
		if err.kind != .None {
			return err
		}
		entry = next
	}
	return {}
}

