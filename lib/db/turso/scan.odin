// Pre-compiled zero-reflection struct scanner and strict row validation.
package turso

import "base:runtime"
import "core:mem"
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

STRUCT_PLAN_INLINE :: 32

// Struct_Plan holds pre-resolved result-column to struct-field bindings.
Struct_Plan :: struct {
	type_id:        typeid,
	type_size:      int,
	bindings:       [STRUCT_PLAN_INLINE]Field_Binding,
	binding_count:  int,
	spill:          []Field_Binding,
	allocator:      runtime.Allocator,
	validate_utf8:  bool,
	strict_columns: bool,
}

// struct_plan_build resolves tags, field offsets and result columns once.
struct_plan_build :: proc{
	_struct_plan_build_stmt,
	_struct_plan_build_names,
}

@(private = "package", require_results)
_struct_plan_build_stmt :: proc(
	$T: typeid,
	s: ^Stmt,
	opts := Scan_Options{},
	allocator := context.allocator,
) -> (plan: Struct_Plan, err: Error) {
	if s == nil || s.allocator.procedure == nil {
		return {}, .Invalid_Argument
	}
	count := column_count(s)
	tmp, aerr := make([]string, count, allocator)
	if aerr != nil {
		return {}, .Out_Of_Memory
	}
	defer delete(tmp, allocator)
	for i in 0 ..< count {
		tmp[i] = column_name(s, i)
	}
	return _struct_plan_build_core(T, tmp, opts, allocator)
}

@(private = "package", require_results)
_struct_plan_build_names :: proc(
	$T: typeid,
	col_names: []string,
	opts := Scan_Options{},
	allocator := context.allocator,
) -> (plan: Struct_Plan, err: Error) {
	return _struct_plan_build_core(T, col_names, opts, allocator)
}

@(private = "package", require_results)
_struct_plan_build_core :: proc(
	T: typeid,
	col_names: []string,
	opts: Scan_Options,
	allocator: runtime.Allocator,
) -> (plan: Struct_Plan, err: Error) {
	ti := type_info_of(T)
	base := _unwrap_named(ti)
	st, is_struct := base.variant.(^runtime.Type_Info_Struct)
	if !is_struct {
		return {}, .Invalid_Argument
	}
	plan.type_id = T
	plan.type_size = base.size
	plan.allocator = allocator
	plan.validate_utf8 = opts.validate_utf8
	plan.strict_columns = opts.strict_columns
	count := len(col_names)
	matched := 0
	for ci in 0 ..< count {
		_, found := _find_field(st, col_names[ci])
		if !found {
			if opts.strict_columns {
				return {}, .Unknown_Column
			}
			continue
		}
		matched += 1
	}
	if matched > STRUCT_PLAN_INLINE {
		spill, aerr := make([]Field_Binding, matched, allocator)
		if aerr != nil {
			return {}, .Out_Of_Memory
		}
		plan.spill = spill
	}
	bi := 0
	for ci in 0 ..< count {
		fi, found := _find_field(st, col_names[ci])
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

// scan_stmt_borrowed decodes the current row borrowing text/blob from Stmt.
@(require_results)
scan_stmt_borrowed :: proc(plan: ^Struct_Plan, s: ^Stmt, dst: ^$T) -> Error {
	return _scan_stmt(plan, s, rawptr(dst), typeid_of(T), false, context.allocator)
}

// scan_stmt_owned decodes the current row copying text/blob with allocator.
@(require_results)
scan_stmt_owned :: proc(
	plan: ^Struct_Plan,
	s: ^Stmt,
	dst: ^$T,
	allocator := context.allocator,
) -> Error {
	return _scan_stmt(plan, s, rawptr(dst), typeid_of(T), true, allocator)
}

// scan_row_borrowed decodes the current statement row borrowing text/blob.
@(require_results)
scan_row_borrowed :: proc(plan: ^Struct_Plan, s: ^Stmt, dst: ^$T) -> Error {
	return scan_stmt_borrowed(plan, s, dst)
}

// scan_row_owned decodes the current statement row copying text/blob.
@(require_results)
scan_row_owned :: proc(
	plan: ^Struct_Plan,
	s: ^Stmt,
	dst: ^$T,
	allocator := context.allocator,
) -> Error {
	return scan_stmt_owned(plan, s, dst, allocator)
}

@(private)
_unwrap_named :: proc(ti: ^runtime.Type_Info) -> ^runtime.Type_Info {
	t := ti
	for {
		named, ok := t.variant.(^runtime.Type_Info_Named)
		if !ok {
			return t
		}
		t = named.base
	}
}

@(private)
_type_is_maybe :: proc(ti: ^runtime.Type_Info) -> bool {
	t := ti
	for {
		named, ok := t.variant.(^runtime.Type_Info_Named)
		if !ok {
			return false
		}
		if strings.has_prefix(named.name, "Maybe(") {
			return true
		}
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
			if !uok || len(u.variants) != 1 || u.tag_type == nil {
				return {}, false, 0, 0, false
			}
			if u.tag_type.size < 1 || u.tag_type.size > 8 {
				return {}, false, 0, 0, false
			}
			inner := u.variants[0]
			k, kok := _classify_basic(inner)
			if !kok {
				return {}, false, 0, 0, false
			}
			// Odin union payloads start at offset 0; tag sits at tag_offset.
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
		if t.size == 4 {
			return .F32, true
		}
		if t.size == 8 {
			return .F64, true
		}
	case ^runtime.Type_Info_String:
		if !x.is_cstring {
			return .String, true
		}
	case ^runtime.Type_Info_Slice:
		elem := _unwrap_named(x.elem)
		if elem.size == 1 {
			#partial switch e in elem.variant {
			case ^runtime.Type_Info_Integer:
				if !e.signed {
					return .Bytes, true
				}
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
				if i < len(tag) {
					return tag[vstart:i], true
				}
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
		if tag == "-" {
			return "", true, true
		}
		if len(tag) > 0 {
			return tag, false, true
		}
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
		if name == col_name {
			return fi, true
		}
	}
	for fi in 0 ..< int(st.field_count) {
		name, skip, explicit := _field_col_name(st, fi)
		if skip || explicit {
			continue
		}
		if _ascii_equal_fold(name, col_name) {
			return fi, true
		}
	}
	return 0, false
}

@(private)
_ascii_equal_fold :: proc(a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		ca, cb := a[i], b[i]
		if ca >= 'A' && ca <= 'Z' {
			ca += 32
		}
		if cb >= 'A' && cb <= 'Z' {
			cb += 32
		}
		if ca != cb {
			return false
		}
	}
	return true
}

@(private)
_make_binding :: proc(st: ^runtime.Type_Info_Struct, fi, ci: int) -> (Field_Binding, Error) {
	kind, is_maybe, tag_off, tag_size, ok := _classify_field(st.types[fi])
	if !ok {
		return {}, .Type_Mismatch
	}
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
		if b.field_offset == off {
			return true
		}
	}
	return false
}

@(private)
_plan_bindings :: proc(p: ^Struct_Plan) -> []Field_Binding {
	if p.spill != nil {
		return p.spill[:p.binding_count]
	}
	if p.binding_count < 0 {
		return nil
	}
	if p.binding_count > STRUCT_PLAN_INLINE {
		return p.bindings[:]
	}
	return p.bindings[:p.binding_count]
}

@(private)
_scan_stmt :: proc(
	plan: ^Struct_Plan,
	s: ^Stmt,
	dst: rawptr,
	tid: typeid,
	owned: bool,
	allocator: runtime.Allocator,
) -> Error {
	if plan == nil || s == nil || dst == nil {
		return .Invalid_Argument
	}
	if plan.type_id != tid {
		return .Type_Mismatch
	}
	bindings := _plan_bindings(plan)
	base := cast(uintptr)dst
	if len(bindings) == 0 {
		return .None
	}
	if s.current_row < 0 || s.current_row >= len(s.result_rows) {
		return .Missing_Column
	}
	row_values := s.result_rows[s.current_row].values
	validate := plan.validate_utf8
	written := 0
	for &b in bindings {
		ci := b.col_index
		if ci < 0 || ci >= len(row_values) {
			if owned {
				_cleanup_owned(base, bindings[:written], allocator)
			}
			return .Missing_Column
		}
		if err := _scan_field(&b, row_values[ci], base, validate, owned, allocator); err != .None {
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
_scan_field :: #force_inline proc(
	b: ^Field_Binding,
	m: Mem,
	base: uintptr,
	validate_utf8: bool,
	owned: bool,
	allocator: runtime.Allocator,
) -> Error {
	if m.kind == .Null {
		if !b.is_maybe {
			return .Null_Into_Non_Null
		}
		ptr := cast(^u8)(base + b.val_offset)
		mem.zero(ptr, _kind_size(b.field_kind))
		_set_tag(base + b.ok_offset, b.tag_size, false)
		return .None
	}
	// Offsets come from matched struct Type_Info; plan.type_id already equals T.
	ptr := base + b.val_offset
	if err := _scan_value(b.field_kind, m, ptr, validate_utf8, owned, allocator); err != .None {
		return err
	}
	if b.is_maybe {
		_set_tag(base + b.ok_offset, b.tag_size, true)
	}
	return .None
}

@(private)
_scan_value :: #force_inline proc(
	kind: Field_Kind,
	m: Mem,
	ptr: uintptr,
	validate_utf8: bool,
	owned: bool,
	allocator: runtime.Allocator,
) -> Error {
	switch kind {
	case .Bool:
		if m.kind != .Int {
			return .Type_Mismatch
		}
		(cast(^bool)ptr)^ = m.i != 0
		return .None
	case .I8, .I16, .I32, .I64:
		if m.kind != .Int {
			return .Type_Mismatch
		}
		return _scan_signed(kind, m.i, ptr)
	case .U8, .U16, .U32, .U64:
		if m.kind != .Int {
			return .Type_Mismatch
		}
		if m.i < 0 {
			return .Integer_Overflow
		}
		return _scan_unsigned(kind, u64(m.i), ptr)
	case .F32, .F64:
		v: f64
		if m.kind == .Real {
			v = m.r
		} else if m.kind == .Int {
			v = f64(m.i)
		} else {
			return .Type_Mismatch
		}
		return _scan_float(kind, v, ptr)
	case .String:
		return _scan_string(m, ptr, validate_utf8, owned, allocator)
	case .Bytes:
		return _scan_bytes(m, ptr, owned, allocator)
	}
	return .Type_Mismatch
}

@(private)
_scan_signed :: #force_inline proc(kind: Field_Kind, v: i64, ptr: uintptr) -> Error {
	#partial switch kind {
	case .I8:
		if v < i64(min(i8)) || v > i64(max(i8)) {
			return .Integer_Overflow
		}
		(cast(^i8)ptr)^ = i8(v)
	case .I16:
		if v < i64(min(i16)) || v > i64(max(i16)) {
			return .Integer_Overflow
		}
		(cast(^i16)ptr)^ = i16(v)
	case .I32:
		if v < i64(min(i32)) || v > i64(max(i32)) {
			return .Integer_Overflow
		}
		(cast(^i32)ptr)^ = i32(v)
	case .I64:
		(cast(^i64)ptr)^ = v
	}
	return .None
}

@(private)
_scan_unsigned :: #force_inline proc(kind: Field_Kind, v: u64, ptr: uintptr) -> Error {
	#partial switch kind {
	case .U8:
		if v > u64(max(u8)) {
			return .Integer_Overflow
		}
		(cast(^u8)ptr)^ = u8(v)
	case .U16:
		if v > u64(max(u16)) {
			return .Integer_Overflow
		}
		(cast(^u16)ptr)^ = u16(v)
	case .U32:
		if v > u64(max(u32)) {
			return .Integer_Overflow
		}
		(cast(^u32)ptr)^ = u32(v)
	case .U64:
		(cast(^u64)ptr)^ = v
	}
	return .None
}

@(private)
_scan_float :: #force_inline proc(kind: Field_Kind, v: f64, ptr: uintptr) -> Error {
	if kind == .F32 {
		lim := f64(max(f32))
		if v > lim || v < -lim {
			return .Integer_Overflow
		}
		(cast(^f32)ptr)^ = f32(v)
	} else {
		(cast(^f64)ptr)^ = v
	}
	return .None
}

@(private)
_scan_string :: #force_inline proc(
	m: Mem,
	ptr: uintptr,
	validate_utf8: bool,
	owned: bool,
	allocator: runtime.Allocator,
) -> Error {
	if m.kind != .Text {
		return .Type_Mismatch
	}
	s := mem_as_string(m.bytes)
	if validate_utf8 && !utf8.valid_string(s) {
		return .Invalid_UTF8
	}
	if !owned {
		(cast(^string)ptr)^ = s
		return .None
	}
	if len(s) == 0 {
		(cast(^string)ptr)^ = ""
		return .None
	}
	buf, aerr := make([]u8, len(s), allocator)
	if aerr != nil {
		return .Out_Of_Memory
	}
	copy(buf, m.bytes)
	(cast(^string)ptr)^ = string(buf)
	return .None
}

@(private)
_scan_bytes :: #force_inline proc(
	m: Mem,
	ptr: uintptr,
	owned: bool,
	allocator: runtime.Allocator,
) -> Error {
	if m.kind != .Blob {
		return .Type_Mismatch
	}
	if !owned {
		(cast(^[]u8)ptr)^ = m.bytes
		return .None
	}
	if len(m.bytes) == 0 {
		(cast(^[]u8)ptr)^ = nil
		return .None
	}
	buf, aerr := make([]u8, len(m.bytes), allocator)
	if aerr != nil {
		return .Out_Of_Memory
	}
	copy(buf, m.bytes)
	(cast(^[]u8)ptr)^ = buf
	return .None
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
	case .String:
		return size_of(string)
	case .Bytes:
		return size_of([]u8)
	}
	return 0
}

@(private)
_set_tag :: #force_inline proc(addr: uintptr, size: u8, present: bool) {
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
_cleanup_owned :: proc(base: uintptr, bindings: []Field_Binding, allocator: runtime.Allocator) {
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
		if b.is_maybe {
			_set_tag(base + b.ok_offset, b.tag_size, false)
		}
	}
}
