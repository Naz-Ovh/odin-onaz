package mysql

import "base:runtime"
import "core:mem"
import "core:strconv"
import "core:unicode/utf8"

// Scan_Options controls optional strict validation during planning and scanning.
Scan_Options :: struct {
	strict_columns: bool,
	validate_utf8:  bool,
}

SCAN_INLINE_COLUMNS :: 32

@(private)
Scan_Kind :: enum u8 {
	Skip,
	Signed,
	Unsigned,
	Float32,
	Float64,
	Bool,
	String,
	Bytes,
}

@(private)
Scan_Field :: struct {
	kind:         Scan_Kind,
	int_size:     u8,
	is_maybe:     bool,
	offset:       uintptr,
	tag_offset:   uintptr,
	payload_size: int,
}

// Struct_Plan maps result columns to struct fields once per result set.
Struct_Plan :: struct {
	type_id:       typeid,
	opts:          Scan_Options,
	column_count:  int,
	allocator:     runtime.Allocator,
	fields_inline: [SCAN_INLINE_COLUMNS]Scan_Field,
	fields_spill:  []Scan_Field,
	has_spill:     bool,
}

@(private)
scan_plan_fields :: proc(plan: ^Struct_Plan) -> []Scan_Field {
	if plan.has_spill {
		return plan.fields_spill[:plan.column_count]
	}
	return plan.fields_inline[:plan.column_count]
}

@(private)
parse_db_tag :: proc(tag: string) -> (value: string, present: bool) {
	i := 0
	for i < len(tag) {
		for i < len(tag) && (tag[i] == ' ' || tag[i] == '\t' || tag[i] == '\n' || tag[i] == '\r') {
			i += 1
		}
		if i >= len(tag) {
			break
		}
		key_start := i
		for i < len(tag) && tag[i] != ':' && tag[i] != ' ' && tag[i] != '\t' &&
		    tag[i] != '\n' && tag[i] != '\r' {
			i += 1
		}
		key := tag[key_start:i]
		for i < len(tag) && (tag[i] == ' ' || tag[i] == '\t') {
			i += 1
		}
		if i >= len(tag) || tag[i] != ':' {
			break
		}
		i += 1
		for i < len(tag) && (tag[i] == ' ' || tag[i] == '\t') {
			i += 1
		}
		if i >= len(tag) || tag[i] != '"' {
			break
		}
		i += 1
		val_start := i
		for i < len(tag) {
			if tag[i] == '\\' && i + 1 < len(tag) {
				i += 2
				continue
			}
			if tag[i] == '"' {
				break
			}
			i += 1
		}
		if i >= len(tag) {
			break
		}
		val := tag[val_start:i]
		i += 1
		if key == "db" {
			return val, true
		}
	}
	return "", false
}

@(private)
scan_field_name :: proc(si: ^runtime.Type_Info_Struct, idx: int) -> (name: string, ignored: bool) {
	if tagged, present := parse_db_tag(si.tags[idx]); present {
		if tagged == "-" {
			return "", true
		}
		if len(tagged) > 0 {
			return tagged, false
		}
	}
	return si.names[idx], false
}

@(private)
scan_ascii_fold :: proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}

@(private)
scan_name_equal :: proc(a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if scan_ascii_fold(a[i]) != scan_ascii_fold(b[i]) {
			return false
		}
	}
	return true
}

@(private)
scan_field_scalar :: proc(ti: ^runtime.Type_Info, offset: uintptr, out: ^Scan_Field) -> Error {
	base := runtime.type_info_base(ti)
	if ii, ok := base.variant.(^runtime.Type_Info_Integer); ok {
		if base.size != 1 && base.size != 2 && base.size != 4 && base.size != 8 {
			return .Type_Mismatch
		}
		out.kind = .Signed if ii.signed else .Unsigned
		out.int_size = u8(base.size)
		out.offset = offset
		return .None
	}
	if _, ok := base.variant.(^runtime.Type_Info_Float); ok {
		if base.size == 4 {
			out.kind = .Float32
			out.offset = offset
			return .None
		}
		if base.size == 8 {
			out.kind = .Float64
			out.offset = offset
			return .None
		}
		return .Type_Mismatch
	}
	if _, ok := base.variant.(^runtime.Type_Info_Boolean); ok {
		out.kind = .Bool
		out.offset = offset
		return .None
	}
	if si, ok := base.variant.(^runtime.Type_Info_String); ok {
		if si.is_cstring || si.encoding != .UTF_8 {
			return .Type_Mismatch
		}
		out.kind = .String
		out.offset = offset
		return .None
	}
	if sl, ok := base.variant.(^runtime.Type_Info_Slice); ok {
		if sl.elem == nil || sl.elem.id != typeid_of(u8) {
			return .Type_Mismatch
		}
		out.kind = .Bytes
		out.offset = offset
		return .None
	}
	return .Type_Mismatch
}

@(private)
scan_field_from_type :: proc(ti: ^runtime.Type_Info, offset: uintptr, out: ^Scan_Field) -> Error {
	base := runtime.type_info_base(ti)
	if u, ok := base.variant.(^runtime.Type_Info_Union); ok {
		if u.no_nil || u.shared_nil || len(u.variants) != 1 || u.tag_type == nil {
			return .Type_Mismatch
		}
		tag_base := runtime.type_info_base(u.tag_type)
		tag_int, tok := tag_base.variant.(^runtime.Type_Info_Integer)
		if !tok || tag_int.signed || tag_base.size != 8 {
			return .Type_Mismatch
		}
		payload := runtime.type_info_base(u.variants[0])
		out.is_maybe = true
		out.tag_offset = offset + u.tag_offset
		out.payload_size = payload.size
		return scan_field_scalar(payload, offset, out)
	}
	return scan_field_scalar(base, offset, out)
}

// struct_plan_build resolves db tags, field offsets and Maybe payload/tag layout once.
@(require_results)
struct_plan_build :: proc(
	$T: typeid,
	cols: []Column_Def,
	opts := Scan_Options{},
	allocator := context.allocator,
) -> (
	plan: Struct_Plan,
	err: Error,
) {
	a := use_allocator(allocator)
	ti := runtime.type_info_base(type_info_of(T))
	si, ok := ti.variant.(^runtime.Type_Info_Struct)
	if !ok {
		return {}, .Type_Mismatch
	}
	plan.type_id = typeid_of(T)
	plan.opts = opts
	plan.column_count = len(cols)
	plan.allocator = a
	slots: []Scan_Field
	if len(cols) > SCAN_INLINE_COLUMNS {
		plan.fields_spill = make([]Scan_Field, len(cols), a)
		if plan.fields_spill == nil {
			return {}, .Out_Of_Memory
		}
		plan.has_spill = true
		slots = plan.fields_spill[:len(cols)]
	} else {
		slots = plan.fields_inline[:len(cols)]
	}
	for col, ci in cols {
		matched := -1
		for fi in 0 ..< int(si.field_count) {
			fname, ignored := scan_field_name(si, fi)
			if ignored {
				continue
			}
			if scan_name_equal(col.name, fname) {
				matched = fi
				break
			}
		}
		if matched < 0 {
			if opts.strict_columns {
				struct_plan_destroy(&plan)
				return {}, .Unknown_Column
			}
			continue
		}
		slot := &slots[ci]
		slot^ = Scan_Field{}
		if serr := scan_field_from_type(si.types[matched], si.offsets[matched], slot); serr != .None {
			struct_plan_destroy(&plan)
			return {}, serr
		}
	}
	if opts.strict_columns {
		for fi in 0 ..< int(si.field_count) {
			fname, ignored := scan_field_name(si, fi)
			if ignored {
				continue
			}
			found := false
			for col in cols {
				if scan_name_equal(col.name, fname) {
					found = true
					break
				}
			}
			if !found {
				struct_plan_destroy(&plan)
				return {}, .Missing_Column
			}
		}
	}
	return plan, .None
}

// struct_plan_destroy frees any spill storage owned by plan.
struct_plan_destroy :: proc(plan: ^Struct_Plan) {
	if plan == nil {
		return
	}
	if plan.has_spill && plan.fields_spill != nil {
		delete(plan.fields_spill, plan.allocator)
	}
	plan^ = {}
}

@(private)
scan_parse_decimal :: proc(bytes: []u8) -> (neg: bool, mag: u128, syntax_ok: bool, overflow: bool) {
	if len(bytes) == 0 {
		return false, 0, false, false
	}
	i := 0
	if bytes[0] == '-' {
		neg = true
		i = 1
	} else if bytes[0] == '+' {
		i = 1
	}
	if i >= len(bytes) {
		return false, 0, false, false
	}
	limit := ~u128(0)
	for ; i < len(bytes); i += 1 {
		c := bytes[i]
		if c < '0' || c > '9' {
			return false, 0, false, false
		}
		if !overflow {
			digit := u128(c - '0')
			if mag > (limit - digit) / 10 {
				overflow = true
			} else {
				mag = mag * 10 + digit
			}
		}
	}
	return neg, mag, true, overflow
}

@(private)
scan_bytes_to_i64 :: proc(bytes: []u8) -> (v: i64, err: Error) {
	neg, mag, syntax_ok, overflow := scan_parse_decimal(bytes)
	if !syntax_ok {
		return 0, .Type_Mismatch
	}
	if overflow {
		return 0, .Integer_Overflow
	}
	if neg {
		min_mag := u128(1) << 63
		if mag > min_mag {
			return 0, .Integer_Overflow
		}
		if mag == min_mag {
			return min(i64), .None
		}
		return -i64(mag), .None
	}
	if mag > u128(max(i64)) {
		return 0, .Integer_Overflow
	}
	return i64(mag), .None
}

@(private)
scan_bytes_to_u64 :: proc(bytes: []u8) -> (v: u64, err: Error) {
	neg, mag, syntax_ok, overflow := scan_parse_decimal(bytes)
	if !syntax_ok {
		return 0, .Type_Mismatch
	}
	if overflow {
		return 0, .Integer_Overflow
	}
	if neg && mag != 0 {
		return 0, .Integer_Overflow
	}
	if mag > u128(max(u64)) {
		return 0, .Integer_Overflow
	}
	return u64(mag), .None
}

@(private)
scan_value_to_i64 :: #force_inline proc(v: ^Value) -> (i64, Error) {
	switch v.kind {
	case .Int:
		return v.i, .None
	case .Uint:
		if v.u > u64(max(i64)) {
			return 0, .Integer_Overflow
		}
		return i64(v.u), .None
	case .Bytes:
		return scan_bytes_to_i64(v.bytes)
	case .Null, .Float, .Double, .Date, .DateTime, .Time:
		return 0, .Type_Mismatch
	}
	return 0, .Type_Mismatch
}

@(private)
scan_value_to_u64 :: #force_inline proc(v: ^Value) -> (u64, Error) {
	switch v.kind {
	case .Uint:
		return v.u, .None
	case .Int:
		if v.i < 0 {
			return 0, .Integer_Overflow
		}
		return u64(v.i), .None
	case .Bytes:
		return scan_bytes_to_u64(v.bytes)
	case .Null, .Float, .Double, .Date, .DateTime, .Time:
		return 0, .Type_Mismatch
	}
	return 0, .Type_Mismatch
}

@(private)
scan_value_to_f64 :: #force_inline proc(v: ^Value) -> (f64, Error) {
	switch v.kind {
	case .Double, .Float:
		return v.f, .None
	case .Int:
		return f64(v.i), .None
	case .Uint:
		return f64(v.u), .None
	case .Bytes:
		s := transmute(string)v.bytes
		parsed, ok := strconv.parse_f64(s)
		if !ok {
			return 0, .Type_Mismatch
		}
		return parsed, .None
	case .Null, .Date, .DateTime, .Time:
		return 0, .Type_Mismatch
	}
	return 0, .Type_Mismatch
}

@(private)
scan_value_to_bool :: #force_inline proc(v: ^Value) -> (bool, Error) {
	switch v.kind {
	case .Int:
		if v.i == 0 { return false, .None }
		if v.i == 1 { return true, .None }
		return false, .Type_Mismatch
	case .Uint:
		if v.u == 0 { return false, .None }
		if v.u == 1 { return true, .None }
		return false, .Type_Mismatch
	case .Bytes:
		s := transmute(string)v.bytes
		if s == "0" || s == "false" || s == "f" { return false, .None }
		if s == "1" || s == "true" || s == "t" { return true, .None }
		return false, .Type_Mismatch
	case .Null, .Float, .Double, .Date, .DateTime, .Time:
		return false, .Type_Mismatch
	}
	return false, .Type_Mismatch
}

@(private)
scan_signed_bounds :: #force_inline proc(size: u8) -> (lo, hi: i64) {
	switch size {
	case 1: return i64(min(i8)), i64(max(i8))
	case 2: return i64(min(i16)), i64(max(i16))
	case 4: return i64(min(i32)), i64(max(i32))
	case 8: return min(i64), max(i64)
	}
	return 0, 0
}

@(private)
scan_unsigned_max :: #force_inline proc(size: u8) -> u64 {
	switch size {
	case 1: return u64(max(u8))
	case 2: return u64(max(u16))
	case 4: return u64(max(u32))
	case 8: return max(u64)
	}
	return 0
}

@(private)
scan_store_signed :: #force_inline proc(p: rawptr, size: u8, v: i64) {
	switch size {
	case 1: (^i8)(p)^ = i8(v)
	case 2: (^i16)(p)^ = i16(v)
	case 4: (^i32)(p)^ = i32(v)
	case 8: (^i64)(p)^ = v
	}
}

@(private)
scan_store_unsigned :: #force_inline proc(p: rawptr, size: u8, v: u64) {
	switch size {
	case 1: (^u8)(p)^ = u8(v)
	case 2: (^u16)(p)^ = u16(v)
	case 4: (^u32)(p)^ = u32(v)
	case 8: (^u64)(p)^ = v
	}
}

@(private)
scan_write_tag :: #force_inline proc(base: rawptr, slot: Scan_Field, value: u64) {
	(^u64)(rawptr(uintptr(base) + slot.tag_offset))^ = value
}

@(private)
scan_read_tag :: #force_inline proc(base: rawptr, slot: Scan_Field) -> u64 {
	return (^u64)(rawptr(uintptr(base) + slot.tag_offset))^
}

@(private)
scan_store_slot :: #force_inline proc(plan: ^Struct_Plan, slot: Scan_Field, v: ^Value, base: rawptr) -> Error {
	p := rawptr(uintptr(base) + slot.offset)
	switch slot.kind {
	case .Skip:
		return .None
	case .Signed:
		iv, err := scan_value_to_i64(v)
		if err != .None { return err }
		lo, hi := scan_signed_bounds(slot.int_size)
		if iv < lo || iv > hi { return .Integer_Overflow }
		scan_store_signed(p, slot.int_size, iv)
	case .Unsigned:
		uv, err := scan_value_to_u64(v)
		if err != .None { return err }
		if uv > scan_unsigned_max(slot.int_size) { return .Integer_Overflow }
		scan_store_unsigned(p, slot.int_size, uv)
	case .Float32:
		fv, err := scan_value_to_f64(v)
		if err != .None { return err }
		(^f32)(p)^ = f32(fv)
	case .Float64:
		fv, err := scan_value_to_f64(v)
		if err != .None { return err }
		(^f64)(p)^ = fv
	case .Bool:
		bv, err := scan_value_to_bool(v)
		if err != .None { return err }
		(^bool)(p)^ = bv
	case .String:
		if v.kind != .Bytes { return .Type_Mismatch }
		if plan.opts.validate_utf8 && !utf8.valid_string(transmute(string)v.bytes) {
			return .Invalid_UTF8
		}
		(^string)(p)^ = transmute(string)v.bytes
	case .Bytes:
		if v.kind != .Bytes { return .Type_Mismatch }
		(^[]u8)(p)^ = v.bytes
	}
	return .None
}

@(private)
scan_row_common :: proc(plan: ^Struct_Plan, vals: []Value, base: rawptr) -> Error {
	if len(vals) < plan.column_count {
		return .Missing_Column
	}
	if len(vals) > plan.column_count {
		return .Unknown_Column
	}
	slots := scan_plan_fields(plan)
	for slot, i in slots {
		if slot.kind == .Skip {
			continue
		}
		v := &vals[i]
		p := rawptr(uintptr(base) + slot.offset)
		if v.kind == .Null {
			if !slot.is_maybe {
				return .Null_Into_Non_Null
			}
			if slot.payload_size > 0 {
				mem.zero(p, slot.payload_size)
			}
			scan_write_tag(base, slot, 0)
			continue
		}
		if err := scan_store_slot(plan, slot, v, base); err != .None {
			return err
		}
		if slot.is_maybe {
			scan_write_tag(base, slot, 1)
		}
	}
	return .None
}

@(private)
scan_slot_seen_earlier :: proc(slots: []Scan_Field, idx: int) -> bool {
	for j in 0 ..< idx {
		if slots[j].kind == .Skip {
			continue
		}
		if slots[j].offset == slots[idx].offset {
			return true
		}
	}
	return false
}

@(private)
scan_free_cloned_until :: proc(
	plan: ^Struct_Plan,
	base: rawptr,
	allocator: runtime.Allocator,
	limit: int,
) {
	slots := scan_plan_fields(plan)
	for slot, i in slots {
		if i >= limit {
			break
		}
		if slot.kind != .String && slot.kind != .Bytes {
			continue
		}
		if scan_slot_seen_earlier(slots, i) {
			continue
		}
		if slot.is_maybe && scan_read_tag(base, slot) == 0 {
			continue
		}
		p := rawptr(uintptr(base) + slot.offset)
		if slot.kind == .String {
			old := (^string)(p)^
			if len(old) > 0 {
				delete(transmute([]u8)old, allocator)
			}
			(^string)(p)^ = ""
		} else {
			old := (^[]u8)(p)^
			if len(old) > 0 {
				delete(old, allocator)
			}
			(^[]u8)(p)^ = nil
		}
	}
}

@(private)
scan_clone_owned :: proc(plan: ^Struct_Plan, base: rawptr, allocator: runtime.Allocator) -> Error {
	slots := scan_plan_fields(plan)
	for slot, i in slots {
		if slot.kind != .String && slot.kind != .Bytes {
			continue
		}
		if scan_slot_seen_earlier(slots, i) {
			continue
		}
		if slot.is_maybe && scan_read_tag(base, slot) == 0 {
			continue
		}
		p := rawptr(uintptr(base) + slot.offset)
		if slot.kind == .String {
			old := (^string)(p)^
			if len(old) == 0 {
				(^string)(p)^ = ""
				continue
			}
			copied, cerr := clone_owned_bytes(transmute([]u8)old, allocator)
			if cerr != .None {
				scan_free_cloned_until(plan, base, allocator, i)
				return .Out_Of_Memory
			}
			(^string)(p)^ = string(copied)
		} else {
			old := (^[]u8)(p)^
			if len(old) == 0 {
				(^[]u8)(p)^ = nil
				continue
			}
			copied, cerr := clone_owned_bytes(old, allocator)
			if cerr != .None {
				scan_free_cloned_until(plan, base, allocator, i)
				return .Out_Of_Memory
			}
			(^[]u8)(p)^ = copied
		}
	}
	return .None
}

// scan_text_row_borrowed scans text-row values into dst without allocation; strings borrow vals.
@(require_results)
scan_text_row_borrowed :: proc(plan: ^Struct_Plan, vals: []Value, dst: ^$T) -> Error {
	if plan == nil || dst == nil {
		return .Invalid_Argument
	}
	if plan.type_id != typeid_of(T) {
		return .Type_Mismatch
	}
	dst^ = {}
	return scan_row_common(plan, vals, rawptr(dst))
}

// scan_binary_row_borrowed scans binary-row values into dst without allocation; byte data borrows vals.
@(require_results)
scan_binary_row_borrowed :: proc(plan: ^Struct_Plan, vals: []Value, dst: ^$T) -> Error {
	if plan == nil || dst == nil {
		return .Invalid_Argument
	}
	if plan.type_id != typeid_of(T) {
		return .Type_Mismatch
	}
	dst^ = {}
	return scan_row_common(plan, vals, rawptr(dst))
}

// scan_text_row_owned scans text-row values and copies strings/[]u8 with allocator.
@(require_results)
scan_text_row_owned :: proc(
	plan: ^Struct_Plan,
	vals: []Value,
	dst: ^$T,
	allocator := context.allocator,
) -> Error {
	if plan == nil || dst == nil {
		return .Invalid_Argument
	}
	if plan.type_id != typeid_of(T) {
		return .Type_Mismatch
	}
	a := use_allocator(allocator)
	dst^ = {}
	if err := scan_row_common(plan, vals, rawptr(dst)); err != .None {
		dst^ = {}
		return err
	}
	if err := scan_clone_owned(plan, rawptr(dst), a); err != .None {
		dst^ = {}
		return err
	}
	return .None
}

// scan_binary_row_owned scans binary-row values and copies strings/[]u8 with allocator.
@(require_results)
scan_binary_row_owned :: proc(
	plan: ^Struct_Plan,
	vals: []Value,
	dst: ^$T,
	allocator := context.allocator,
) -> Error {
	if plan == nil || dst == nil {
		return .Invalid_Argument
	}
	if plan.type_id != typeid_of(T) {
		return .Type_Mismatch
	}
	a := use_allocator(allocator)
	dst^ = {}
	if err := scan_row_common(plan, vals, rawptr(dst)); err != .None {
		dst^ = {}
		return err
	}
	if err := scan_clone_owned(plan, rawptr(dst), a); err != .None {
		dst^ = {}
		return err
	}
	return .None
}
