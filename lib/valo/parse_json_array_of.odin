// Streamed struct-array (array_of) parsing over an active njson Cursor.
package valo

import "base:runtime"
import "onaz:encoding/njson"

@(private, require_results)
array_of_buf_duplicate :: proc(data: rawptr, elem_size, n: int) -> bool {
	if data == nil || n <= 1 || elem_size <= 0 {
		return false
	}
	// Contiguous backing buffer of n elements of elem_size bytes owned by buf.
	base := cast([^]u8)data
	for i := 0; i < n; i += 1 {
		for j := i + 1; j < n; j += 1 {
			same := true
			for k := 0; k < elem_size; k += 1 {
				if base[i * elem_size + k] != base[j * elem_size + k] {
					same = false
					break
				}
			}
			if same {
				return true
			}
		}
	}
	return false
}

@(private, require_results)
parse_array_of_field :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	f: ^Field,
	link: ^Path_Link,
) -> bool {
	kind, type_msg, proceed, stop := field_precheck(ctx, c, link, f)
	if !proceed {
		return stop
	}
	if kind != .Array {
		return wrong_type_and_skip(ctx, c, link, type_msg)
	}
	if !ctx.alloc_mode {
		if push_pipe(ctx, link, Pipe_Error{code = .Out_Of_Memory}) {
			return true
		}
		if serr := njson.cursor_skip(c); serr.code != .None {
			return push_syntax(ctx, link)
		}
		return false
	}
	spec, ok := f.spec.(Array_Of_Spec)
	if !ok {
		return false
	}
	if enter_err := njson.cursor_enter_array(c); enter_err.code != .None {
		return push_syntax(ctx, link)
	}
	steps := spec.steps.data[:spec.steps.len]
	buf: runtime.Raw_Dynamic_Array
	first := true
	count := 0
	item_failed := false
	for {
		more, eerr := njson.cursor_next_elem(c, &first)
		if eerr.code != .None {
			spec.slice_ops.destroy_buf(&buf)
			return push_syntax(ctx, link)
		}
		if !more {
			break
		}
		item_ptr, pushed := spec.slice_ops.push_item(&buf, ctx.sink.allocator)
		if !pushed {
			_ = push_pipe(ctx, link, Pipe_Error{code = .Out_Of_Memory})
			spec.slice_ops.destroy_buf(&buf)
			return true
		}
		elem_link := Path_Link{parent = link, index = count, is_index = true}
		item_kind, ikerr := njson.cursor_peek_kind(c)
		if ikerr.code != .None {
			spec.slice_ops.destroy_buf(&buf)
			return push_syntax(ctx, link)
		}
		if item_kind != .Object {
			if wrong_type_and_skip(ctx, c, &elem_link, "") {
				spec.slice_ops.destroy_buf(&buf)
				return true
			}
			item_failed = true
			count += 1
			continue
		}
		items_buf: [MAX_BOUND_FIELDS]Field
		children := spec.bind_trampoline(item_ptr, spec.bind_fn, items_buf[:])
		before := sink_issue_total(ctx.sink)
		if parse_json_object_cursor(ctx, c, children, &elem_link, false) {
			spec.slice_ops.destroy_buf(&buf)
			return true
		}
		if sink_issue_total(ctx.sink) > before {
			item_failed = true
		}
		count += 1
	}
	duplicate := false
	if !item_failed && array_steps_need_unique(steps) {
		duplicate = array_of_buf_duplicate(buf.data, spec.elem_size, count)
	}
	rule_stop, rule_failed := apply_array_rules(ctx, steps, link, count, duplicate)
	if rule_failed {
		item_failed = true
	}
	if rule_stop {
		spec.slice_ops.destroy_buf(&buf)
		return true
	}
	if item_failed {
		spec.slice_ops.destroy_buf(&buf)
		return false
	}
	if f.target != nil {
		spec.slice_ops.commit_buf(f.target, &buf)
	} else {
		spec.slice_ops.destroy_buf(&buf)
	}
	return false
}
