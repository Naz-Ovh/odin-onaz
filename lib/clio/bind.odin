// Struct-tag binding built on parse_command_into with no heap allocation.
package clio

import "base:runtime"
import "core:reflect"
import "core:strings"

@(private)
BIND_MAX_FLAGS :: 32

@(private)
BIND_MAX_POS :: 16

@(private)
BIND_MAX_SLOTS :: 48

@(private)
BIND_MAX_ARGS :: 128

@(private)
Bind_Field_Meta :: struct {
	offset:     uintptr,
	ft:         ^runtime.Type_Info,
	kind:       Value_Kind,
	enum_ti:    ^runtime.Type_Info_Enum,
	name:       string,
	positional: bool,
	count:      bool,
}

@(private)
Tag_Info :: struct {
	has_tag:       bool,
	skip:          bool,
	positional:    bool,
	required:      bool,
	has_required:  bool,
	optional:      bool,
	global:        bool,
	multiple:      bool,
	hidden:        bool,
	count:         bool,
	short:         u8,
	long:          string,
	env:           string,
	default_value: string,
	help:          string,
	value_name:    string,
}

@(private)
parse_clio_tag :: proc(raw_tag: string) -> Tag_Info {
	info: Tag_Info
	value, ok := reflect.struct_tag_lookup(reflect.Struct_Tag(raw_tag), "clio")
	if !ok {
		return info
	}
	info.has_tag = true
	if value == "-" {
		info.skip = true
		return info
	}
	rest := value
	for len(rest) > 0 {
		comma := strings.index_byte(rest, ',')
		token := rest[:comma] if comma >= 0 else rest
		rest = rest[comma + 1:] if comma >= 0 else ""
		if len(token) == 0 {
			continue
		}
		eq := strings.index_byte(token, '=')
		key := token[:eq] if eq >= 0 else token
		val := token[eq + 1:] if eq >= 0 else ""
		switch key {
		case "pos":
			info.positional = true
		case "required":
			info.required = true
			info.has_required = true
		case "optional":
			info.optional = true
		case "global":
			info.global = true
		case "multiple":
			info.multiple = true
		case "hidden":
			info.hidden = true
		case "count":
			info.count = true
		case "short":
			if len(val) > 0 {
				info.short = val[0]
			}
		case "long":
			info.long = val
		case "name":
			if len(info.long) == 0 {
				info.long = val
			}
		case "env":
			info.env = val
		case "default":
			info.default_value = val
		case "help":
			info.help = val
		case "value":
			info.value_name = val
		}
	}
	return info
}

@(private)
classify_field :: proc(ft: ^runtime.Type_Info) -> (kind: Value_Kind, enum_ti: ^runtime.Type_Info_Enum, ok: bool) {
	ti := runtime.type_info_base(ft)
	if _, is_bool := ti.variant.(^runtime.Type_Info_Boolean); is_bool {
		return .Bool, nil, true
	}
	if iti, is_int := ti.variant.(^runtime.Type_Info_Integer); is_int {
		if iti.signed {
			return .Int, nil, true
		}
		return .Uint, nil, true
	}
	if _, is_float := ti.variant.(^runtime.Type_Info_Float); is_float {
		return .Float, nil, true
	}
	if _, is_string := ti.variant.(^runtime.Type_Info_String); is_string {
		return .String, nil, true
	}
	if eti, is_enum := ti.variant.(^runtime.Type_Info_Enum); is_enum {
		return .String, eti, true
	}
	return .String, nil, false
}

@(private)
bind_tag_name :: proc(tag: Tag_Info, field_name: string) -> string {
	if len(tag.long) > 0 {
		return tag.long
	}
	return field_name
}

@(private)
write_signed_checked :: proc(ptr: rawptr, size: int, value: i64) -> bool {
	switch size {
	case 1:
		if value < i64(min(i8)) || value > i64(max(i8)) {
			return false
		}
		(^i8)(ptr)^ = i8(value)
	case 2:
		if value < i64(min(i16)) || value > i64(max(i16)) {
			return false
		}
		(^i16)(ptr)^ = i16(value)
	case 4:
		if value < i64(min(i32)) || value > i64(max(i32)) {
			return false
		}
		(^i32)(ptr)^ = i32(value)
	case 8:
		(^i64)(ptr)^ = value
	case:
		return false
	}
	return true
}

@(private)
write_unsigned_checked :: proc(ptr: rawptr, size: int, value: u64) -> bool {
	switch size {
	case 1:
		if value > u64(max(u8)) {
			return false
		}
		(^u8)(ptr)^ = u8(value)
	case 2:
		if value > u64(max(u16)) {
			return false
		}
		(^u16)(ptr)^ = u16(value)
	case 4:
		if value > u64(max(u32)) {
			return false
		}
		(^u32)(ptr)^ = u32(value)
	case 8:
		(^u64)(ptr)^ = value
	case:
		return false
	}
	return true
}

@(private)
write_enum_bits :: proc(ptr: rawptr, size: int, bits: u64) -> bool {
	switch size {
	case 1:
		(^u8)(ptr)^ = u8(bits)
	case 2:
		(^u16)(ptr)^ = u16(bits)
	case 4:
		(^u32)(ptr)^ = u32(bits)
	case 8:
		(^u64)(ptr)^ = bits
	case:
		return false
	}
	return true
}

@(private)
assign_enum_name :: proc(ptr: rawptr, eti: ^runtime.Type_Info_Enum, text: string, field_name: string) -> Parse_Error {
	for name, i in eti.names {
		if name == text {
			if !write_enum_bits(ptr, eti.base.size, u64(eti.values[i])) {
				return Parse_Error{kind = .Invalid_Value, name = field_name, message = "unsupported enum width"}
			}
			return {}
		}
	}
	return Parse_Error{
		kind       = .Invalid_Choice,
		name       = field_name,
		value      = text,
		suggestion = suggest_from_strings(text, eti.names),
		message    = "invalid choice",
	}
}

@(private)
assign_slot_field :: proc(
	ptr: rawptr,
	ft: ^runtime.Type_Info,
	kind: Value_Kind,
	enum_ti: ^runtime.Type_Info_Enum,
	slot: ^Match_Value,
	name: string,
) -> Parse_Error {
	ti := runtime.type_info_base(ft)
	if enum_ti != nil {
		return assign_enum_name(ptr, enum_ti, slot.raw, name)
	}
	switch kind {
	case .Bool:
		(^bool)(ptr)^ = slot.bool_value
	case .Int:
		if !write_signed_checked(ptr, ti.size, slot.int_value) {
			return Parse_Error{kind = .Invalid_Value, name = name, value = slot.raw, message = "integer out of range"}
		}
	case .Uint:
		if !write_unsigned_checked(ptr, ti.size, slot.uint_value) {
			return Parse_Error{kind = .Invalid_Value, name = name, value = slot.raw, message = "integer out of range"}
		}
	case .Float:
		if ti.size == 4 {
			(^f32)(ptr)^ = f32(slot.float_value)
		} else if ti.size == 8 {
			(^f64)(ptr)^ = slot.float_value
		} else {
			return Parse_Error{kind = .Invalid_Value, name = name, message = "unsupported float width"}
		}
	case .String:
		(^string)(ptr)^ = slot.raw
	case .Count:
		if iti, is_int := ti.variant.(^runtime.Type_Info_Integer); is_int {
			if iti.signed {
				if !write_signed_checked(ptr, ti.size, i64(slot.count)) {
					return Parse_Error{kind = .Invalid_Value, name = name, message = "count out of range"}
				}
			} else if !write_unsigned_checked(ptr, ti.size, u64(slot.count)) {
				return Parse_Error{kind = .Invalid_Value, name = name, message = "count out of range"}
			}
		}
	}
	return {}
}

@(private)
assign_text_field :: proc(
	ptr: rawptr,
	ft: ^runtime.Type_Info,
	kind: Value_Kind,
	enum_ti: ^runtime.Type_Info_Enum,
	text: string,
	name: string,
) -> Parse_Error {
	if enum_ti != nil {
		return assign_enum_name(ptr, enum_ti, text, name)
	}
	parsed, ok := parse_scalar(kind, text)
	if !ok {
		return Parse_Error{kind = .Invalid_Value, name = name, value = text, message = "invalid value"}
	}
	temp := Match_Value{
		present     = true,
		kind        = kind,
		name        = name,
		raw         = text,
		int_value   = parsed.int_value,
		uint_value  = parsed.uint_value,
		float_value = parsed.float_value,
		bool_value  = parsed.bool_value,
		count       = parsed.count,
	}
	return assign_slot_field(ptr, ft, kind, nil, &temp, name)
}

@(private)
build_bind_command :: proc(
	st: ^runtime.Type_Info_Struct,
	flags_arr: []Flag,
	pos_arr: []Positional,
	meta_arr: []Bind_Field_Meta,
) -> (cmd: Command, meta_count: int, err: Parse_Error) {
	flag_count := 0
	pos_count := 0
	for i in 0 ..< int(st.field_count) {
		tag := parse_clio_tag(st.tags[i])
		if !tag.has_tag || tag.skip {
			continue
		}
		field_name := st.names[i]
		kind, enum_ti, ok := classify_field(st.types[i])
		if !ok {
			return Command{}, 0, Parse_Error{
				kind = .Invalid_Value, name = field_name, message = "unsupported field type",
			}
		}
		if meta_count >= len(meta_arr) {
			return Command{}, 0, Parse_Error{kind = .Out_Of_Memory, message = "too many tagged fields"}
		}
		choices: []string
		if enum_ti != nil {
			choices = enum_ti.names
		}
		name := bind_tag_name(tag, field_name)
		meta_arr[meta_count] = Bind_Field_Meta{
			offset     = st.offsets[i],
			ft         = st.types[i],
			kind       = kind,
			enum_ti    = enum_ti,
			name       = name,
			positional = tag.positional,
			count      = tag.count,
		}
		meta_count += 1
		if tag.positional {
			if pos_count >= len(pos_arr) {
				return Command{}, 0, Parse_Error{kind = .Out_Of_Memory, message = "too many positional fields"}
			}
			required := tag.required
			if !tag.has_required {
				required = !tag.optional && len(tag.default_value) == 0
			}
			pos_arr[pos_count] = Positional{
				name          = name,
				kind          = kind,
				help          = tag.help,
				value_name    = tag.value_name,
				default_value = tag.default_value,
				choices       = choices,
				required      = required,
				multiple      = tag.multiple,
				hidden        = tag.hidden,
			}
			pos_count += 1
			continue
		}
		if flag_count >= len(flags_arr) {
			return Command{}, 0, Parse_Error{kind = .Out_Of_Memory, message = "too many flag fields"}
		}
		flag_kind := kind
		if tag.count && (kind == .Int || kind == .Uint) {
			flag_kind = .Count
		}
		flags_arr[flag_count] = Flag{
			name          = name,
			short         = tag.short,
			kind          = flag_kind,
			help          = tag.help,
			value_name    = tag.value_name,
			default_value = tag.default_value,
			env           = tag.env,
			choices       = choices,
			required      = tag.required,
			global        = tag.global,
			multiple      = tag.multiple,
			hidden        = tag.hidden,
		}
		flag_count += 1
	}
	return Command{
		name        = "command",
		flags       = flags_arr[:flag_count],
		positionals = pos_arr[:pos_count],
	}, meta_count, {}
}

@(private)
assign_bound_fields :: proc(
	meta: []Bind_Field_Meta,
	dst: rawptr,
	res: ^Match_Result,
) -> Parse_Error {
	for entry in meta {
		ptr := rawptr(uintptr(dst) + entry.offset)
		if entry.positional {
			text, found := match_positional(res, entry.name)
			if !found {
				continue
			}
			if err := assign_text_field(ptr, entry.ft, entry.kind, entry.enum_ti, text, entry.name); err.kind != .None {
				return err
			}
			continue
		}
		slot := match_slot(res, entry.name)
		if slot == nil || !slot_available(slot) {
			continue
		}
		assign_kind := entry.kind
		if entry.count && (entry.kind == .Int || entry.kind == .Uint) {
			assign_kind = .Count
		}
		if err := assign_slot_field(ptr, entry.ft, assign_kind, entry.enum_ti, slot, entry.name); err.kind != .None {
			return err
		}
	}
	return {}
}

// bind_args parses args into dst fields selected by clio struct tags.
@(require_results)
bind_args :: proc(
	args: []string,
	dst: ^$T,
	env_fn: Env_Lookup_Proc = nil,
	env_data: rawptr = nil,
) -> Parse_Error {
	if dst == nil {
		return Parse_Error{kind = .Invalid_Value, message = "nil destination"}
	}
	if len(args) > BIND_MAX_ARGS {
		return Parse_Error{kind = .Out_Of_Memory, message = "too many arguments"}
	}
	ti := runtime.type_info_base(type_info_of(T))
	st, is_struct := ti.variant.(^runtime.Type_Info_Struct)
	if !is_struct {
		return Parse_Error{kind = .Invalid_Value, message = "destination is not a struct"}
	}
	// Every used element is overwritten before it is read; skip zero-filling the stack buffers.
	flags_arr: [BIND_MAX_FLAGS]Flag = ---
	pos_arr: [BIND_MAX_POS]Positional = ---
	slots_arr: [BIND_MAX_SLOTS]Match_Value = ---
	pos_buf_arr: [BIND_MAX_ARGS]string = ---
	meta_arr: [BIND_MAX_FLAGS + BIND_MAX_POS]Bind_Field_Meta = ---
	cmd, meta_count, build_err := build_bind_command(st, flags_arr[:], pos_arr[:], meta_arr[:])
	if build_err.kind != .None {
		return build_err
	}
	res, parse_err := parse_command_into(
		&cmd,
		args,
		slots_arr[:BIND_MAX_SLOTS],
		pos_buf_arr[:BIND_MAX_ARGS],
		env_fn,
		env_data,
	)
	if parse_err.kind != .None {
		return parse_err
	}
	return assign_bound_fields(meta_arr[:meta_count], rawptr(dst), &res)
}

// parse_struct is an alias for bind_args.
@(require_results)
parse_struct :: proc(
	args: []string,
	dst: ^$T,
	env_fn: Env_Lookup_Proc = nil,
	env_data: rawptr = nil,
) -> Parse_Error {
	return bind_args(args, dst, env_fn, env_data)
}
