// Core errors, reports and inline schema specs for zero-reflection validation.
package valo

import "base:runtime"
import "core:container/small_array"

// Maximum number of steps stored inline per field, rule, element pipe or object.
MAX_INLINE_STEPS :: 12

// Code identifies the reason a value failed validation.
Code :: enum u8 {
	None,
	Required,
	Null_Not_Allowed,
	Wrong_Type,
	Out_Of_Range,
	Too_Short,
	Too_Long,
	Exact_Len,
	Min,
	Max,
	Range,
	Gt,
	Lt,
	Multiple_Of,
	Not_Finite,
	Not_In_Choices,
	Prefix,
	Suffix,
	Contains,
	Invalid_Email,
	Invalid_Url,
	Invalid_Uuid,
	Invalid_Ipv4,
	Invalid_Ipv6,
	Invalid_Date,
	Invalid_Datetime,
	Invalid_Slug,
	Invalid_Semver,
	Invalid_Hex,
	Invalid_Digits,
	Invalid_Alpha,
	Invalid_Alnum,
	Must_Be_True,
	Must_Be_False,
	Too_Few_Items,
	Too_Many_Items,
	Duplicate_Item,
	Fixed_Len_Mismatch,
	Unknown_Field,
	Syntax,
	Scratch_Too_Small,
	Out_Of_Memory,
	Custom,
}

// Issue describes one validation failure and holds its numeric limits.
Issue :: struct {
	path:          string,
	code:          Code,
	message:       string,
	limit_i64:     i64,
	limit_hi_i64:  i64,
	limit_u64:     u64,
	limit_hi_u64:  u64,
	limit_f64:     f64,
	limit_hi_f64:  f64,
}

// Option_Flag switches parser and validation behaviour.
Option_Flag :: enum u8 {
	Fail_Fast,
	Strict,
	Coerce,
	Rune_Len,
}

// Option_Flags is the option bit set carried by Options.
Option_Flags :: bit_set[Option_Flag]

// Format_Msg_Proc customizes issue messages globally.
Format_Msg_Proc :: #type proc(issue: Issue, user_data: rawptr) -> string

// Options carries validation flags and the global message callback.
Options :: struct {
	flags:      Option_Flags,
	format_msg: Format_Msg_Proc,
	user_data:  rawptr,
}

// Report is a validation result with optional allocator-owned issue storage.
Report :: struct {
	ok:             bool,
	issues:         []Issue,
	overflowed:     bool,
	owned_issues:   [dynamic]Issue,
	owned_strings:  [dynamic]string,
	allocator:      runtime.Allocator,
}

// report_destroy releases every allocator-owned string and issue buffer.
report_destroy :: proc(r: ^Report) {
	for s in r.owned_strings {
		delete(s, r.allocator)
	}
	delete(r.owned_strings)
	delete(r.owned_issues)
	r^ = {}
}

// default_message returns the built-in English message for a failure code.
@(require_results)
default_message :: proc(code: Code) -> string {
	switch code {
	case .None:
		return "ok"
	case .Required:
		return "is required"
	case .Null_Not_Allowed:
		return "null is not allowed"
	case .Wrong_Type:
		return "has the wrong type"
	case .Out_Of_Range:
		return "is out of range"
	case .Too_Short:
		return "is too short"
	case .Too_Long:
		return "is too long"
	case .Exact_Len:
		return "has the wrong length"
	case .Min:
		return "is below the minimum"
	case .Max:
		return "is above the maximum"
	case .Range:
		return "is outside the range"
	case .Gt:
		return "is not greater than the limit"
	case .Lt:
		return "is not less than the limit"
	case .Multiple_Of:
		return "is not a multiple of the factor"
	case .Not_Finite:
		return "is not finite"
	case .Not_In_Choices:
		return "is not an allowed choice"
	case .Prefix:
		return "does not start with the prefix"
	case .Suffix:
		return "does not end with the suffix"
	case .Contains:
		return "does not contain the text"
	case .Invalid_Email:
		return "is not a valid email address"
	case .Invalid_Url:
		return "is not a valid URL"
	case .Invalid_Uuid:
		return "is not a valid UUID"
	case .Invalid_Ipv4:
		return "is not a valid IPv4 address"
	case .Invalid_Ipv6:
		return "is not a valid IPv6 address"
	case .Invalid_Date:
		return "is not a valid date"
	case .Invalid_Datetime:
		return "is not a valid datetime"
	case .Invalid_Slug:
		return "is not a valid slug"
	case .Invalid_Semver:
		return "is not a valid semantic version"
	case .Invalid_Hex:
		return "is not hexadecimal"
	case .Invalid_Digits:
		return "is not decimal digits"
	case .Invalid_Alpha:
		return "is not alphabetic"
	case .Invalid_Alnum:
		return "is not alphanumeric"
	case .Must_Be_True:
		return "must be true"
	case .Must_Be_False:
		return "must be false"
	case .Too_Few_Items:
		return "has too few items"
	case .Too_Many_Items:
		return "has too many items"
	case .Duplicate_Item:
		return "contains a duplicate item"
	case .Fixed_Len_Mismatch:
		return "does not match the fixed length"
	case .Unknown_Field:
		return "is an unknown field"
	case .Syntax:
		return "has invalid syntax"
	case .Scratch_Too_Small:
		return "scratch buffer is too small"
	case .Out_Of_Memory:
		return "out of memory"
	case .Custom:
		return "is invalid"
	}
	return "is invalid"
}

// Target_Kind records the concrete target shape bound by a Field.
Target_Kind :: enum u8 {
	None,
	String,
	Bool,
	I8,
	I16,
	I32,
	I64,
	Int,
	U8,
	U16,
	U32,
	U64,
	Uint,
	F32,
	F64,
	Slice_String,
	Slice_Bool,
	Slice_I8,
	Slice_I16,
	Slice_I32,
	Slice_I64,
	Slice_Int,
	Slice_U8,
	Slice_U16,
	Slice_U32,
	Slice_U64,
	Slice_Uint,
	Slice_F32,
	Slice_F64,
	Dyn_String,
	Dyn_Bool,
	Dyn_I8,
	Dyn_I16,
	Dyn_I32,
	Dyn_I64,
	Dyn_Int,
	Dyn_U8,
	Dyn_U16,
	Dyn_U32,
	Dyn_U64,
	Dyn_Uint,
	Dyn_F32,
	Dyn_F64,
	Fixed_String,
	Fixed_Bool,
	Fixed_I8,
	Fixed_I16,
	Fixed_I32,
	Fixed_I64,
	Fixed_Int,
	Fixed_U8,
	Fixed_U16,
	Fixed_U32,
	Fixed_U64,
	Fixed_Uint,
	Fixed_F32,
	Fixed_F64,
	Object,
	Array_Of_Slice,
	Array_Of_Dyn,
	Array_Of_Pure,
}

// Scalar and array spec payloads hold inline step storage.
Str_Spec :: struct {
	steps: small_array.Small_Array(MAX_INLINE_STEPS, Str_Step),
}

Int_Spec :: struct {
	steps: small_array.Small_Array(MAX_INLINE_STEPS, Int_Step),
}

Uint_Spec :: struct {
	steps: small_array.Small_Array(MAX_INLINE_STEPS, Uint_Step),
}

Float_Spec :: struct {
	steps: small_array.Small_Array(MAX_INLINE_STEPS, Float_Step),
}

Bool_Spec :: struct {
	steps: small_array.Small_Array(MAX_INLINE_STEPS, Bool_Step),
}

Str_Array_Spec :: struct {
	steps: small_array.Small_Array(MAX_INLINE_STEPS, Str_Array_Step),
}

Int_Array_Spec :: struct {
	steps: small_array.Small_Array(MAX_INLINE_STEPS, Int_Array_Step),
}

Uint_Array_Spec :: struct {
	steps: small_array.Small_Array(MAX_INLINE_STEPS, Uint_Array_Step),
}

Float_Array_Spec :: struct {
	steps: small_array.Small_Array(MAX_INLINE_STEPS, Float_Array_Step),
}

Bool_Array_Spec :: struct {
	steps: small_array.Small_Array(MAX_INLINE_STEPS, Bool_Array_Step),
}

// Object_Spec holds nested child fields and object-level steps.
Object_Spec :: struct {
	children: []Field,
	steps:    small_array.Small_Array(MAX_INLINE_STEPS, Object_Step),
}

// Array_Of_Ops is the zero-reflection slice/dynamic-array strategy per element type.
Array_Of_Ops :: struct {
	get_len:     proc(target: rawptr) -> int,
	elem_ptr:    proc(target: rawptr, index: int) -> rawptr,
	push_item:   proc(buf: ^runtime.Raw_Dynamic_Array, allocator: runtime.Allocator) -> (rawptr, bool),
	commit_buf:  proc(target: rawptr, buf: ^runtime.Raw_Dynamic_Array),
	destroy_buf: proc(buf: ^runtime.Raw_Dynamic_Array),
}

// Array_Of_Spec binds a struct-array target plus its per-item binding recipe.
Array_Of_Spec :: struct {
	steps:           small_array.Small_Array(MAX_INLINE_STEPS, Array_Step),
	elem_size:       int,
	elem_align:      int,
	bind_fn:         rawptr,
	bind_trampoline: proc(item_ptr: rawptr, bind_fn: rawptr, buf: []Field) -> []Field,
	slice_ops:       Array_Of_Ops,
}

// Field_Spec stores one category's inline steps or nested descriptor.
Field_Spec :: union {
	Str_Spec,
	Int_Spec,
	Uint_Spec,
	Float_Spec,
	Bool_Spec,
	Str_Array_Spec,
	Int_Array_Spec,
	Uint_Array_Spec,
	Float_Array_Spec,
	Bool_Array_Spec,
	Object_Spec,
	Array_Of_Spec,
}

// Field binds a name to a target pointer, kind and inline step spec.
Field :: struct {
	name:      string,
	target:    rawptr,
	kind:      Target_Kind,
	fixed_len: int,
	spec:      Field_Spec,
}

// Rule is a targetless Field used by pure-data validation schemas.
Rule :: Field

@(private)
make_slice_ops :: proc($T: typeid) -> Array_Of_Ops {
	return Array_Of_Ops{
		get_len = proc(target: rawptr) -> int {
			if target == nil {
				return 0
			}
			dst := cast(^[]T)target
			return len(dst^)
		},
		elem_ptr = proc(target: rawptr, index: int) -> rawptr {
			if target == nil {
				return nil
			}
			dst := cast(^[]T)target
			if index < 0 || index >= len(dst^) {
				return nil
			}
			s := dst^
			return rawptr(&s[index])
		},
		push_item = proc(buf: ^runtime.Raw_Dynamic_Array, allocator: runtime.Allocator) -> (rawptr, bool) {
			if buf == nil {
				return nil, false
			}
			if buf.allocator.procedure == nil {
				buf.allocator = allocator
			}
			d := cast(^[dynamic]T)buf
			_, err := append(d, T{})
			if err != nil {
				return nil, false
			}
			return rawptr(&d[len(d) - 1]), true
		},
		commit_buf = proc(target: rawptr, buf: ^runtime.Raw_Dynamic_Array) {
			if target == nil || buf == nil {
				return
			}
			d := (cast(^[dynamic]T)buf)^
			dst := cast(^[]T)target
			dst^ = d[:]
			buf^ = runtime.Raw_Dynamic_Array{}
		},
		destroy_buf = proc(buf: ^runtime.Raw_Dynamic_Array) {
			if buf == nil {
				return
			}
			d := cast(^[dynamic]T)buf
			delete(d^)
			buf^ = runtime.Raw_Dynamic_Array{}
		},
	}
}

// make_dyn_ops builds dynamic-array streaming and cleanup procs for type T.
@(private)
make_dyn_ops :: proc($T: typeid) -> Array_Of_Ops {
	return Array_Of_Ops{
		get_len = proc(target: rawptr) -> int {
			if target == nil {
				return 0
			}
			dst := cast(^[dynamic]T)target
			return len(dst^)
		},
		elem_ptr = proc(target: rawptr, index: int) -> rawptr {
			if target == nil {
				return nil
			}
			dst := cast(^[dynamic]T)target
			if index < 0 || index >= len(dst^) {
				return nil
			}
			d := dst^
			return rawptr(&d[index])
		},
		push_item = proc(buf: ^runtime.Raw_Dynamic_Array, allocator: runtime.Allocator) -> (rawptr, bool) {
			if buf == nil {
				return nil, false
			}
			if buf.allocator.procedure == nil {
				buf.allocator = allocator
			}
			d := cast(^[dynamic]T)buf
			_, err := append(d, T{})
			if err != nil {
				return nil, false
			}
			return rawptr(&d[len(d) - 1]), true
		},
		commit_buf = proc(target: rawptr, buf: ^runtime.Raw_Dynamic_Array) {
			if target == nil || buf == nil {
				return
			}
			d := (cast(^[dynamic]T)buf)^
			dst := cast(^[dynamic]T)target
			dst^ = d
			buf^ = runtime.Raw_Dynamic_Array{}
		},
		destroy_buf = proc(buf: ^runtime.Raw_Dynamic_Array) {
			if buf == nil {
				return
			}
			d := cast(^[dynamic]T)buf
			delete(d^)
			buf^ = runtime.Raw_Dynamic_Array{}
		},
	}
}

// array_of_slice binds a struct-array target backed by a slice.
array_of_slice :: proc(
	name: string,
	target: ^[]$T,
	bind: proc(item: ^T, buf: []Field) -> []Field,
	steps: ..Array_Step,
) -> Field {
	spec: Array_Of_Spec
	pack_steps(&spec.steps, steps)
	spec.elem_size = size_of(T)
	spec.elem_align = align_of(T)
	spec.bind_fn = rawptr(bind)
	spec.bind_trampoline = proc(item_ptr: rawptr, bind_fn: rawptr, buf: []Field) -> []Field {
		if item_ptr == nil || bind_fn == nil {
			return nil
		}
		bf := cast(proc(item: ^T, buf: []Field) -> []Field)bind_fn
		return bf(cast(^T)item_ptr, buf)
	}
	spec.slice_ops = make_slice_ops(T)
	return Field{name = name, target = rawptr(target), kind = .Array_Of_Slice, spec = spec}
}

// array_of_dyn binds a struct-array target backed by a dynamic array.
array_of_dyn :: proc(
	name: string,
	target: ^[dynamic]$T,
	bind: proc(item: ^T, buf: []Field) -> []Field,
	steps: ..Array_Step,
) -> Field {
	spec: Array_Of_Spec
	pack_steps(&spec.steps, steps)
	spec.elem_size = size_of(T)
	spec.elem_align = align_of(T)
	spec.bind_fn = rawptr(bind)
	spec.bind_trampoline = proc(item_ptr: rawptr, bind_fn: rawptr, buf: []Field) -> []Field {
		if item_ptr == nil || bind_fn == nil {
			return nil
		}
		bf := cast(proc(item: ^T, buf: []Field) -> []Field)bind_fn
		return bf(cast(^T)item_ptr, buf)
	}
	spec.slice_ops = make_dyn_ops(T)
	return Field{name = name, target = rawptr(target), kind = .Array_Of_Dyn, spec = spec}
}

// array_of selects slice or dynamic-array binding by the target pointer type.
array_of :: proc {
	array_of_slice,
	array_of_dyn,
}
