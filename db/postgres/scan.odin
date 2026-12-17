// Pre-compiled zero-reflection struct scanner and strict row validation.
package postgres
import "base:runtime"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
// Scan_Options controls strict column checks and UTF-8 validation.
Scan_Options :: struct {
	strict_columns: bool,
	validate_utf8:  bool,
}
// Field_Kind is the pre-resolved destination field category.
Field_Kind :: enum u8 {
	Bool,
	I8,
	I16,
	I32,
	I64,
	U8,
	U16,
	U32,
	U64,
	F32,
	F64,
	String,
	Bytes,
}
// Field_Binding maps one result column to one pre-resolved struct field offset.
Field_Binding :: struct {
	col_index:    int,
	field_offset: uintptr,
	field_kind:   Field_Kind,
	is_maybe:     bool,
	val_offset:   uintptr,
	ok_offset:    uintptr,
	tag_size:     u8,
}
// Struct_Plan holds pre-resolved result-column to struct-field bindings for one result set.
Struct_Plan :: struct {
	type_id:         typeid,
	type_size:       int,
	bindings:        [STRUCT_PLAN_INLINE]Field_Binding,
	binding_count:   int,
	spill:           []Field_Binding,
	allocator:       mem.Allocator,
	validate_utf8:   bool,
	strict_columns:  bool,
}
STRUCT_PLAN_INLINE :: 32
// struct_plan_build resolves struct fields, tags and byte offsets once per result set.
@(require_results)
struct_plan_build :: proc(
	$T: typeid,
	cols: []Column_Desc,
	opts := Scan_Options{},
	allocator := context.allocator,
) -> (plan: Struct_Plan, err: Error) {
	ti := type_info_of(T)
	base := _unwrap_named(ti)
	st, is_struct := base.variant.(^runtime.Type_Info_Struct)
	if !is_struct { return {}, .Invalid_Argument }
	plan.type_id = T
	plan.type_size = base.size
	plan.allocator = allocator
	plan.validate_utf8 = opts.validate_utf8
	plan.strict_columns = opts.strict_columns
	matched := 0
	for col in cols {
		_, found := _find_field(st, col.name)
		if !found {
			if opts.strict_columns { return {}, .Unknown_Column }
			continue
		}
		matched += 1
	}
	if matched > STRUCT_PLAN_INLINE {
		spill, aerr := make([]Field_Binding, matched, allocator)
		if aerr != nil { return {}, .Out_Of_Memory }
		plan.spill = spill
	}
	bi := 0
	for col, ci in cols {
		fi, found := _find_field(st, col.name)
		if !found {
			continue
		}
		b, berr := _make_binding(st, fi, ci)
		if berr != .None {
			struct_plan_destroy(&plan)
			return {}, berr
		}
		_plan_store(&plan, bi, b)
		bi += 1
	}
	plan.binding_count = bi
	if opts.strict_columns {
		for fi in 0 ..< int(st.field_count) {
			_, skip, _ := _field_col_name(st, fi)
			if skip || _type_is_maybe(st.types[fi]) {
				continue
			}
			if !_plan_has_field_offset(&plan, st.offsets[fi]) {
				struct_plan_destroy(&plan)
				return {}, .Missing_Column
			}
		}
	}
	return plan, .None
}
// struct_plan_destroy releases an optional >32-column spill slice.
struct_plan_destroy :: proc(p: ^Struct_Plan) {
	if p == nil {
		return
	}
	if p.spill != nil {
		alloc := p.allocator
		if alloc.procedure == nil {
			alloc = context.allocator
		}
		delete(p.spill, alloc)
	}
	p^ = {}
}
// scan_row_borrowed decodes one row into dst, borrowing string and byte slices.
@(require_results)
scan_row_borrowed :: proc(plan: ^Struct_Plan, fields: []Field_View, dst: ^$T) -> Error {
	return _scan_row(plan, fields, rawptr(dst), typeid_of(T), false, context.allocator)
}
// scan_row_owned decodes one row into dst, copying string and byte fields with allocator.
@(require_results)
scan_row_owned :: proc(
	plan: ^Struct_Plan,
	fields: []Field_View,
	dst: ^$T,
	allocator := context.allocator,
) -> Error {
	return _scan_row(plan, fields, rawptr(dst), typeid_of(T), true, allocator)
}
@(private)
_unwrap_named :: proc(ti: ^runtime.Type_Info) -> ^runtime.Type_Info {
	t := ti
	for {
		named, ok := t.variant.(^runtime.Type_Info_Named)
		if !ok { return t }
		t = named.base
	}
}
@(private)
_type_is_maybe :: proc(ti: ^runtime.Type_Info) -> bool {
	t := ti
	for {
		named, ok := t.variant.(^runtime.Type_Info_Named)
		if !ok { return false }
		if strings.has_prefix(named.name, "Maybe(") { return true }
		t = named.base
	}
}
@(private)
_classify_field :: proc(
	ti: ^runtime.Type_Info,
) -> (kind: Field_Kind, is_maybe: bool, tag_offset: uintptr, tag_size: u8, ok: bool) {
	t := ti
	for {
		named, nok := t.variant.(^runtime.Type_Info_Named)
		if !nok {
			break
		}
		if strings.has_prefix(named.name, "Maybe(") {
			ub := _unwrap_named(named.base)
			u, uok := ub.variant.(^runtime.Type_Info_Union)
			if !uok || len(u.variants) != 1 || u.tag_type == nil { return {}, false, 0, 0, false }
			if u.tag_type.size < 1 || u.tag_type.size > 8 { return {}, false, 0, 0, false }
			inner := u.variants[0]
			k, kok := _classify_basic(inner)
			if !kok { return {}, false, 0, 0, false }
			// Odin union payloads start at offset 0; tag sits at Type_Info_Union.tag_offset.
			return k, true, u.tag_offset, u8(u.tag_type.size), true
		}
		t = named.base
	}
	k, kok := _classify_basic(t)
	return k, false, 0, 0, kok
}
@(private)
_classify_basic :: proc(ti: ^runtime.Type_Info) -> (Field_Kind, bool) {
	t := _unwrap_named(ti)
	#partial switch x in t.variant {
	case ^runtime.Type_Info_Boolean:
		return .Bool, true
	case ^runtime.Type_Info_Integer:
		if x.signed {
			switch t.size {
			case 1:
				return .I8, true
			case 2:
				return .I16, true
			case 4:
				return .I32, true
			case 8:
				return .I64, true
			}
		} else {
			switch t.size {
			case 1:
				return .U8, true
			case 2:
				return .U16, true
			case 4:
				return .U32, true
			case 8:
				return .U64, true
			}
		}
	case ^runtime.Type_Info_Float:
		if t.size == 4 { return .F32, true }
		if t.size == 8 { return .F64, true }
	case ^runtime.Type_Info_String:
		if !x.is_cstring { return .String, true }
	case ^runtime.Type_Info_Slice:
		elem := _unwrap_named(x.elem)
		if elem.size == 1 {
			#partial switch e in elem.variant {
			case ^runtime.Type_Info_Integer:
				if !e.signed { return .Bytes, true }
			}
		}
	}
	return .Bool, false
}
@(private)
_parse_db_tag :: proc(tag: string) -> (value: string, found: bool) {
	i := 0
	for i < len(tag) {
		for i < len(tag) && (tag[i] == ' ' || tag[i] == '\t') {
			i += 1
		}
		if i >= len(tag) {
			break
		}
		start := i
		for i < len(tag) && tag[i] != ':' && tag[i] != ' ' && tag[i] != '\t' {
			i += 1
		}
		if i - start == 2 && tag[start:i] == "db" && i < len(tag) && tag[i] == ':' {
			i += 1
			if i < len(tag) && tag[i] == '"' {
				i += 1
				vstart := i
				for i < len(tag) && tag[i] != '"' {
					i += 1
				}
				if i < len(tag) { return tag[vstart:i], true }
				return "", false
			}
		}
		for i < len(tag) && tag[i] != ' ' && tag[i] != '\t' {
			i += 1
		}
	}
	return "", false
}
@(private)
_field_col_name :: proc(st: ^runtime.Type_Info_Struct, fi: int) -> (name: string, skip: bool, explicit: bool) {
	tag, found := _parse_db_tag(st.tags[fi])
	if found {
		if tag == "-" { return "", true, true }
		if len(tag) > 0 { return tag, false, true }
	}
	return st.names[fi], false, false
}
@(private)
_find_field :: proc(st: ^runtime.Type_Info_Struct, col_name: string) -> (field_index: int, found: bool) {
	for fi in 0 ..< int(st.field_count) {
		name, skip, _ := _field_col_name(st, fi)
		if skip {
			continue
		}
		if name == col_name { return fi, true }
	}
	for fi in 0 ..< int(st.field_count) {
		name, skip, explicit := _field_col_name(st, fi)
		if skip || explicit {
			continue
		}
		if _ascii_equal_fold(name, col_name) { return fi, true }
	}
	return 0, false
}
@(private)
_ascii_equal_fold :: proc(a, b: string) -> bool {
	if len(a) != len(b) { return false }
	for i in 0 ..< len(a) {
		ca, cb := a[i], b[i]
		if ca >= 'A' && ca <= 'Z' {
			ca += 32
		}
		if cb >= 'A' && cb <= 'Z' {
			cb += 32
		}
		if ca != cb { return false }
	}
	return true
}
@(private)
_make_binding :: proc(st: ^runtime.Type_Info_Struct, fi, ci: int) -> (Field_Binding, Error) {
	kind, is_maybe, tag_off, tag_size, ok := _classify_field(st.types[fi])
	if !ok { return {}, .Type_Mismatch }
	foff := st.offsets[fi]
	ok_off: uintptr = 0
	if is_maybe {
		ok_off = foff + tag_off
	}
	return Field_Binding{
		col_index = ci,
		field_offset = foff,
		field_kind = kind,
		is_maybe = is_maybe,
		val_offset = foff,
		ok_offset = ok_off,
		tag_size = tag_size,
	}, .None
}
@(private)
_plan_store :: proc(p: ^Struct_Plan, index: int, b: Field_Binding) {
	if index < STRUCT_PLAN_INLINE {
		p.bindings[index] = b
	}
	if p.spill != nil {
		p.spill[index] = b
	}
}
@(private)
_plan_has_field_offset :: proc(p: ^Struct_Plan, off: uintptr) -> bool {
	for b in _plan_bindings(p) {
		if b.field_offset == off { return true }
	}
	return false
}
@(private)
_plan_bindings :: proc(p: ^Struct_Plan) -> []Field_Binding {
	if p.spill != nil { return p.spill[:p.binding_count] }
	if p.binding_count < 0 { return nil }
	if p.binding_count > STRUCT_PLAN_INLINE { return p.bindings[:] }
	return p.bindings[:p.binding_count]
}
@(private)
_scan_row :: proc(
	plan: ^Struct_Plan,
	fields: []Field_View,
	dst: rawptr,
	tid: typeid,
	owned: bool,
	allocator: mem.Allocator,
) -> Error {
	if plan == nil || dst == nil { return .Invalid_Argument }
	if plan.type_id != tid { return .Type_Mismatch }
	bindings := _plan_bindings(plan)
	base := cast(uintptr)dst
	written := 0
	for &b in bindings {
		if b.col_index < 0 || b.col_index >= len(fields) {
			if owned {
				_cleanup_owned(base, bindings[:written], allocator)
			}
			return .Missing_Column
		}
		if err := _scan_field(&b, fields[b.col_index], base, plan.validate_utf8, owned, allocator); err != .None {
			if owned {
				_cleanup_owned(base, bindings[:written], allocator)
			}
			return err
		}
		written += 1
	}
	return .None
}
@(private)
_scan_field :: proc(
	b: ^Field_Binding,
	f: Field_View,
	base: uintptr,
	validate_utf8: bool,
	owned: bool,
	allocator: mem.Allocator,
) -> Error {
	if f.is_null {
		if !b.is_maybe { return .Null_Into_Non_Null }
		ptr := cast(^u8)(base + b.val_offset)
		mem.zero(ptr, _kind_size(b.field_kind))
		_set_tag(base + b.ok_offset, b.tag_size, false)
		return .None
	}
	// Offsets come from the matched struct's Type_Info and type_id already equals T.
	ptr := base + b.val_offset
	if err := _scan_value(b.field_kind, f, ptr, validate_utf8, owned, allocator); err != .None { return err }
	if b.is_maybe {
		_set_tag(base + b.ok_offset, b.tag_size, true)
	}
	return .None
}
@(private)
_scan_value :: proc(
	kind: Field_Kind,
	f: Field_View,
	ptr: uintptr,
	validate_utf8: bool,
	owned: bool,
	allocator: mem.Allocator,
) -> Error {
	if kind == .I64 { return _scan_signed(kind, f, ptr) }
	if kind == .String { return _scan_string(f, ptr, validate_utf8, owned, allocator) }
	if kind == .I32 { return _scan_signed(kind, f, ptr) }
	if kind == .Bool {
		v, ok := _decode_bool_fast(f.data, f.format)
		if !ok { return .Type_Mismatch }
		(cast(^bool)ptr)^ = v
		return .None
	}
	if kind == .F64 || kind == .F32 { return _scan_float(kind, f, ptr) }
	if kind == .Bytes { return _scan_bytes(f, ptr, owned, allocator) }
	if kind == .U64 || kind == .U32 || kind == .U16 || kind == .U8 { return _scan_unsigned(kind, f, ptr) }
	return _scan_signed(kind, f, ptr)
}
@(private)
_scan_signed :: proc(kind: Field_Kind, f: Field_View, ptr: uintptr) -> Error {
	v, err := _decode_signed(f.data, f.format)
	if err != .None { return err }
	if kind == .I64 {
		(cast(^i64)ptr)^ = v
		return .None
	}
	if kind == .I32 {
		if v < i64(min(i32)) || v > i64(max(i32)) { return .Integer_Overflow }
		(cast(^i32)ptr)^ = i32(v)
		return .None
	}
	if kind == .I16 {
		if v < i64(min(i16)) || v > i64(max(i16)) { return .Integer_Overflow }
		(cast(^i16)ptr)^ = i16(v)
		return .None
	}
	if v < i64(min(i8)) || v > i64(max(i8)) { return .Integer_Overflow }
	(cast(^i8)ptr)^ = i8(v)
	return .None
}
@(private)
_scan_unsigned :: proc(kind: Field_Kind, f: Field_View, ptr: uintptr) -> Error {
	v, err := _decode_unsigned(f.data, f.format)
	if err != .None { return err }
	if kind == .U64 {
		(cast(^u64)ptr)^ = v
		return .None
	}
	if kind == .U32 {
		if v > u64(max(u32)) { return .Integer_Overflow }
		(cast(^u32)ptr)^ = u32(v)
		return .None
	}
	if kind == .U16 {
		if v > u64(max(u16)) { return .Integer_Overflow }
		(cast(^u16)ptr)^ = u16(v)
		return .None
	}
	if v > u64(max(u8)) { return .Integer_Overflow }
	(cast(^u8)ptr)^ = u8(v)
	return .None
}
@(private)
_scan_float :: proc(kind: Field_Kind, f: Field_View, ptr: uintptr) -> Error {
	v, err := _decode_float(f.data, f.format)
	if err != .None { return err }
	if kind == .F32 {
		(cast(^f32)ptr)^ = f32(v)
	} else {
		(cast(^f64)ptr)^ = v
	}
	return .None
}
@(private)
_scan_string :: proc(f: Field_View, ptr: uintptr, validate_utf8, owned: bool, allocator: mem.Allocator) -> Error {
	s := string(f.data)
	if validate_utf8 && !utf8.valid_string(s) { return .Invalid_UTF8 }
	if !owned {
		(cast(^string)ptr)^ = s
		return .None
	}
	if len(s) == 0 {
		(cast(^string)ptr)^ = ""
		return .None
	}
	buf, aerr := make([]u8, len(s), allocator)
	if aerr != nil { return .Out_Of_Memory }
	copy(buf, f.data)
	(cast(^string)ptr)^ = string(buf)
	return .None
}
@(private)
_scan_bytes :: proc(f: Field_View, ptr: uintptr, owned: bool, allocator: mem.Allocator) -> Error {
	if f.format == .Binary {
		if !owned {
			(cast(^[]u8)ptr)^ = f.data
			return .None
		}
		if len(f.data) == 0 {
			(cast(^[]u8)ptr)^ = nil
			return .None
		}
		buf, aerr := make([]u8, len(f.data), allocator)
		if aerr != nil { return .Out_Of_Memory }
		copy(buf, f.data)
		(cast(^[]u8)ptr)^ = buf
		return .None
	}
	if !owned { return .Type_Mismatch }
	if len(f.data) < 2 || f.data[0] != '\\' || (f.data[1] != 'x' && f.data[1] != 'X') { return .Type_Mismatch }
	if (len(f.data) - 2) % 2 != 0 { return .Type_Mismatch }
	need := (len(f.data) - 2) / 2
	if need == 0 {
		(cast(^[]u8)ptr)^ = nil
		return .None
	}
	buf, aerr := make([]u8, need, allocator)
	if aerr != nil { return .Out_Of_Memory }
	decoded, ok := decode_bytea(f.data, .Text, buf)
	if !ok {
		delete(buf, allocator)
		return .Type_Mismatch
	}
	(cast(^[]u8)ptr)^ = decoded
	return .None
}
@(private)
_read_u32_be :: #force_inline proc(b: []u8, off: int) -> u32 {
	return u32(b[off]) << 24 | u32(b[off + 1]) << 16 | u32(b[off + 2]) << 8 | u32(b[off + 3])
}
@(private)
_read_i16_be :: #force_inline proc(b: []u8, off: int) -> i16 {
	return i16(u16(b[off]) << 8 | u16(b[off + 1]))
}
@(private)
_decode_bool_fast :: proc(data: []u8, format: Format_Code) -> (bool, bool) {
	if format == .Binary {
		if len(data) != 1 || data[0] > 1 { return false, false }
		return data[0] == 1, true
	}
	switch string(data) {
	case "t", "true", "TRUE", "1", "y", "yes", "on":
		return true, true
	case "f", "false", "FALSE", "0", "n", "no", "off":
		return false, true
	}
	return false, false
}
@(private)
_decode_signed :: proc(data: []u8, format: Format_Code) -> (i64, Error) {
	if format == .Binary {
		if len(data) == 8 {
			hi := _read_u32_be(data, 0)
			lo := _read_u32_be(data, 4)
			return i64((u64(hi) << 32) | u64(lo)), .None
		}
		if len(data) == 4 { return i64(i32(_read_u32_be(data, 0))), .None }
		if len(data) == 2 { return i64(_read_i16_be(data, 0)), .None }
		if len(data) == 1 { return i64(i8(data[0])), .None }
		return 0, .Type_Mismatch
	}
	s := string(data)
	v, ok := strconv.parse_i64_of_base(s, 10)
	if !ok {
		if _looks_like_int(s) { return 0, .Integer_Overflow }
		return 0, .Type_Mismatch
	}
	return v, .None
}
@(private)
_decode_unsigned :: proc(data: []u8, format: Format_Code) -> (u64, Error) {
	if format == .Binary {
		if len(data) == 8 {
			hi := _read_u32_be(data, 0)
			lo := _read_u32_be(data, 4)
			v := i64((u64(hi) << 32) | u64(lo))
			if v < 0 { return 0, .Integer_Overflow }
			return u64(v), .None
		}
		if len(data) == 4 {
			v := i64(i32(_read_u32_be(data, 0)))
			if v < 0 { return 0, .Integer_Overflow }
			return u64(v), .None
		}
		if len(data) == 2 {
			v := i64(_read_i16_be(data, 0))
			if v < 0 { return 0, .Integer_Overflow }
			return u64(v), .None
		}
		if len(data) == 1 { return u64(data[0]), .None }
		return 0, .Type_Mismatch
	}
	s := string(data)
	v, ok := strconv.parse_u64_of_base(s, 10)
	if !ok {
		if _looks_like_int(s) { return 0, .Integer_Overflow }
		return 0, .Type_Mismatch
	}
	return v, .None
}
@(private)
_decode_float :: proc(data: []u8, format: Format_Code) -> (f64, Error) {
	if format == .Binary {
		if len(data) == 8 {
			hi := _read_u32_be(data, 0)
			lo := _read_u32_be(data, 4)
			bits := (u64(hi) << 32) | u64(lo)
			return transmute(f64)bits, .None
		}
		if len(data) == 4 { return f64(transmute(f32)_read_u32_be(data, 0)), .None }
		return 0, .Type_Mismatch
	}
	v, ok := strconv.parse_f64(string(data))
	if !ok { return 0, .Type_Mismatch }
	return v, .None
}
@(private)
_looks_like_int :: proc(s: string) -> bool {
	if len(s) == 0 { return false }
	i := 0
	if s[0] == '+' || s[0] == '-' {
		i = 1
	}
	if i >= len(s) { return false }
	for ; i < len(s); i += 1 {
		if s[i] < '0' || s[i] > '9' { return false }
	}
	return true
}
@(private)
_kind_size :: proc(kind: Field_Kind) -> int {
	#partial switch kind {
	case .Bool, .I8, .U8:
		return 1
	case .I16, .U16:
		return 2
	case .I32, .U32, .F32:
		return 4
	case .I64, .U64, .F64:
		return 8
	case .String, .Bytes:
		return size_of(string)
	}
	return 0
}
@(private)
_set_tag :: proc(addr: uintptr, size: u8, present: bool) {
	p := cast([^]u8)addr
	mem.zero(cast(rawptr)p, int(size))
	if present {
		when ODIN_ENDIAN == .Little {
			p[0] = 1
		} else {
			p[int(size) - 1] = 1
		}
	}
}
@(private)
_cleanup_owned :: proc(base: uintptr, bindings: []Field_Binding, allocator: mem.Allocator) {
	for b in bindings {
		ptr := base + b.val_offset
		switch b.field_kind {
		case .String:
			s := (cast(^string)ptr)^
			if len(s) > 0 {
				delete(transmute([]u8)s, allocator)
				(cast(^string)ptr)^ = ""
			}
		case .Bytes:
			s := (cast(^[]u8)ptr)^
			if len(s) > 0 {
				delete(s, allocator)
				(cast(^[]u8)ptr)^ = nil
			}
		case .Bool, .I8, .I16, .I32, .I64, .U8, .U16, .U32, .U64, .F32, .F64:
		}
	}
}
