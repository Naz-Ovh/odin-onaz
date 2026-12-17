// Target-bound field constructors with compile-time polymorphism.
package valo

import "base:intrinsics"

// Target_Form selects which target shape a kind lookup describes.
@(private)
Target_Form :: enum u8 {
	Scalar,
	Slice,
	Dyn,
	Fixed,
}

// scalar_kind_of maps a concrete scalar type to its base Target_Kind.
@(private)
scalar_kind_of :: proc($T: typeid) -> Target_Kind {
	when T == string {
		return .String
	} else when T == bool {
		return .Bool
	} else when T == i8 {
		return .I8
	} else when T == i16 {
		return .I16
	} else when T == i32 {
		return .I32
	} else when T == i64 {
		return .I64
	} else when T == int {
		return .Int
	} else when T == u8 {
		return .U8
	} else when T == u16 {
		return .U16
	} else when T == u32 {
		return .U32
	} else when T == u64 {
		return .U64
	} else when T == uint {
		return .Uint
	} else when T == f32 {
		return .F32
	} else when T == f64 {
		return .F64
	}
	return .None
}

// kind_of maps a concrete element type and target form to Target_Kind.
@(private)
kind_of :: proc($T: typeid, form: Target_Form) -> Target_Kind {
	base := scalar_kind_of(T)
	if base == .None {
		return .None
	}
	offset := 0
	switch form {
	case .Scalar:
		offset = 0
	case .Slice:
		offset = int(Target_Kind.Slice_String) - int(Target_Kind.String)
	case .Dyn:
		offset = int(Target_Kind.Dyn_String) - int(Target_Kind.String)
	case .Fixed:
		offset = int(Target_Kind.Fixed_String) - int(Target_Kind.String)
	}
	return Target_Kind(int(base) + offset)
}

// field_str binds a string target.
field_str :: proc(name: string, target: ^string, steps: ..Str_Step) -> Field {
	spec: Str_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = .String, spec = spec}
}

// field_bool binds a boolean target.
field_bool :: proc(name: string, target: ^bool, steps: ..Bool_Step) -> Field {
	spec: Bool_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = .Bool, spec = spec}
}

// field_int binds a signed integer target of any width.
field_int :: proc(name: string, target: ^$T, steps: ..Int_Step) -> Field where intrinsics.type_is_integer(T), !intrinsics.type_is_unsigned(T) {
	spec: Int_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = kind_of(T, .Scalar), spec = spec}
}

// field_uint binds an unsigned integer target of any width.
field_uint :: proc(name: string, target: ^$T, steps: ..Uint_Step) -> Field where intrinsics.type_is_integer(T), intrinsics.type_is_unsigned(T) {
	spec: Uint_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = kind_of(T, .Scalar), spec = spec}
}

// field_float binds a float target of any width.
field_float :: proc(name: string, target: ^$T, steps: ..Float_Step) -> Field where intrinsics.type_is_float(T) {
	spec: Float_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = kind_of(T, .Scalar), spec = spec}
}

// field_slice_str binds a string-slice target.
field_slice_str :: proc(name: string, target: ^[]string, steps: ..Str_Array_Step) -> Field {
	spec: Str_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = .Slice_String, spec = spec}
}

// field_slice_bool binds a boolean-slice target.
field_slice_bool :: proc(name: string, target: ^[]bool, steps: ..Bool_Array_Step) -> Field {
	spec: Bool_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = .Slice_Bool, spec = spec}
}

// field_slice_int binds a signed integer-slice target.
field_slice_int :: proc(name: string, target: ^[]$T, steps: ..Int_Array_Step) -> Field where intrinsics.type_is_integer(T), !intrinsics.type_is_unsigned(T) {
	spec: Int_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = kind_of(T, .Slice), spec = spec}
}

// field_slice_uint binds an unsigned integer-slice target.
field_slice_uint :: proc(name: string, target: ^[]$T, steps: ..Uint_Array_Step) -> Field where intrinsics.type_is_integer(T), intrinsics.type_is_unsigned(T) {
	spec: Uint_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = kind_of(T, .Slice), spec = spec}
}

// field_slice_float binds a float-slice target.
field_slice_float :: proc(name: string, target: ^[]$T, steps: ..Float_Array_Step) -> Field where intrinsics.type_is_float(T) {
	spec: Float_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = kind_of(T, .Slice), spec = spec}
}

// field_dyn_str binds a string dynamic-array target.
field_dyn_str :: proc(name: string, target: ^[dynamic]string, steps: ..Str_Array_Step) -> Field {
	spec: Str_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = .Dyn_String, spec = spec}
}

// field_dyn_bool binds a boolean dynamic-array target.
field_dyn_bool :: proc(name: string, target: ^[dynamic]bool, steps: ..Bool_Array_Step) -> Field {
	spec: Bool_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = .Dyn_Bool, spec = spec}
}

// field_dyn_int binds a signed integer dynamic-array target.
field_dyn_int :: proc(name: string, target: ^[dynamic]$T, steps: ..Int_Array_Step) -> Field where intrinsics.type_is_integer(T), !intrinsics.type_is_unsigned(T) {
	spec: Int_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = kind_of(T, .Dyn), spec = spec}
}

// field_dyn_uint binds an unsigned integer dynamic-array target.
field_dyn_uint :: proc(name: string, target: ^[dynamic]$T, steps: ..Uint_Array_Step) -> Field where intrinsics.type_is_integer(T), intrinsics.type_is_unsigned(T) {
	spec: Uint_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = kind_of(T, .Dyn), spec = spec}
}

// field_dyn_float binds a float dynamic-array target.
field_dyn_float :: proc(name: string, target: ^[dynamic]$T, steps: ..Float_Array_Step) -> Field where intrinsics.type_is_float(T) {
	spec: Float_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = kind_of(T, .Dyn), spec = spec}
}

// field_fixed_str binds a fixed string-array target.
field_fixed_str :: proc(name: string, target: ^[$N]string, steps: ..Str_Array_Step) -> Field {
	spec: Str_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = .Fixed_String, fixed_len = N, spec = spec}
}

// field_fixed_bool binds a fixed boolean-array target.
field_fixed_bool :: proc(name: string, target: ^[$N]bool, steps: ..Bool_Array_Step) -> Field {
	spec: Bool_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = .Fixed_Bool, fixed_len = N, spec = spec}
}

// field_fixed_int binds a fixed signed integer-array target.
field_fixed_int :: proc(name: string, target: ^[$N]$T, steps: ..Int_Array_Step) -> Field where intrinsics.type_is_integer(T), !intrinsics.type_is_unsigned(T) {
	spec: Int_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = kind_of(T, .Fixed), fixed_len = N, spec = spec}
}

// field_fixed_uint binds a fixed unsigned integer-array target.
field_fixed_uint :: proc(name: string, target: ^[$N]$T, steps: ..Uint_Array_Step) -> Field where intrinsics.type_is_integer(T), intrinsics.type_is_unsigned(T) {
	spec: Uint_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = kind_of(T, .Fixed), fixed_len = N, spec = spec}
}

// field_fixed_float binds a fixed float-array target.
field_fixed_float :: proc(name: string, target: ^[$N]$T, steps: ..Float_Array_Step) -> Field where intrinsics.type_is_float(T) {
	spec: Float_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, target = rawptr(target), kind = kind_of(T, .Fixed), fixed_len = N, spec = spec}
}

// field binds a named target pointer with steps resolved by its type.
field :: proc {
	field_str,
	field_bool,
	field_int,
	field_uint,
	field_float,
	field_slice_str,
	field_slice_bool,
	field_slice_int,
	field_slice_uint,
	field_slice_float,
	field_dyn_str,
	field_dyn_bool,
	field_dyn_int,
	field_dyn_uint,
	field_dyn_float,
	field_fixed_str,
	field_fixed_bool,
	field_fixed_int,
	field_fixed_uint,
	field_fixed_float,
}
