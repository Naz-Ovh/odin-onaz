// Step constructors, pure-data rule builders and nested objects.
package valo

import "base:builtin"

// msg overrides the message of the previous step when non-empty.
msg :: proc(text: string) -> Step_Msg {
	return Step_Msg{msg = text}
}

// type_msg overrides the wrong-type message when non-empty.
type_msg :: proc(text: string) -> Type_Msg {
	return Type_Msg{msg = text}
}

// required supplies a custom required message shortcut.
required :: proc(text := "") -> Required_Msg {
	return Required_Msg{msg = text}
}

// email supplies a custom email format message shortcut.
email :: proc(text := "") -> Email_Msg {
	return Email_Msg{msg = text}
}

// url supplies a custom URL format message shortcut.
url :: proc(text := "") -> Url_Msg {
	return Url_Msg{msg = text}
}

// uuid supplies a custom UUID format message shortcut.
uuid :: proc(text := "") -> Uuid_Msg {
	return Uuid_Msg{msg = text}
}

// min_i builds a signed minimum step, also used for untyped literals.
min_i :: proc(value: i64, text := "") -> Min_I64 {
	return Min_I64{value = value, msg = text}
}

// min_f builds a float minimum step.
min_f :: proc(value: f64, text := "") -> Min_F64 {
	return Min_F64{value = value, msg = text}
}

// min_type preserves the builtin min(T) form used by format.odin.
min_type :: proc "contextless" ($T: typeid) -> T {
	return builtin.min(T)
}

// min selects min_i/min_f for values and min_type for type limits.
min :: proc {
	min_i,
	min_f,
	min_type,
}

// min_u64 builds an unsigned minimum step without untyped ambiguity.
min_u64 :: proc(value: u64, text := "") -> Min_U64 {
	return Min_U64{value = value, msg = text}
}

// max_i builds a signed maximum step, also used for untyped literals.
max_i :: proc(value: i64, text := "") -> Max_I64 {
	return Max_I64{value = value, msg = text}
}

// max_f builds a float maximum step.
max_f :: proc(value: f64, text := "") -> Max_F64 {
	return Max_F64{value = value, msg = text}
}

// max_type preserves the builtin max(T) form used by format.odin.
max_type :: proc "contextless" ($T: typeid) -> T {
	return builtin.max(T)
}

// max selects max_i/max_f for values and max_type for type limits.
max :: proc {
	max_i,
	max_f,
	max_type,
}

// max_u64 builds an unsigned maximum step without untyped ambiguity.
max_u64 :: proc(value: u64, text := "") -> Max_U64 {
	return Max_U64{value = value, msg = text}
}

// range_i builds a signed inclusive range step.
range_i :: proc(lo, hi: i64, text := "") -> Range_I64 {
	return Range_I64{min = lo, max = hi, msg = text}
}

// range_f builds a float inclusive range step.
range_f :: proc(lo, hi: f64, text := "") -> Range_F64 {
	return Range_F64{min = lo, max = hi, msg = text}
}

// range selects range_i or range_f.
range :: proc {
	range_i,
	range_f,
}

// range_u64 builds an unsigned inclusive range step.
range_u64 :: proc(lo, hi: u64, text := "") -> Range_U64 {
	return Range_U64{min = lo, max = hi, msg = text}
}

// exact_len builds an exact length step.
exact_len :: proc(value: int, text := "") -> Exact_Len {
	return Exact_Len{value = value, msg = text}
}

// gt_i builds a signed greater-than step.
gt_i :: proc(value: i64, text := "") -> Gt_I64 {
	return Gt_I64{value = value, msg = text}
}

// gt_f builds a float greater-than step.
gt_f :: proc(value: f64, text := "") -> Gt_F64 {
	return Gt_F64{value = value, msg = text}
}

// gt selects gt_i or gt_f.
gt :: proc {
	gt_i,
	gt_f,
}

// lt_i builds a signed less-than step.
lt_i :: proc(value: i64, text := "") -> Lt_I64 {
	return Lt_I64{value = value, msg = text}
}

// lt_f builds a float less-than step.
lt_f :: proc(value: f64, text := "") -> Lt_F64 {
	return Lt_F64{value = value, msg = text}
}

// lt selects lt_i or lt_f.
lt :: proc {
	lt_i,
	lt_f,
}

// multiple_of builds a divisibility step.
multiple_of :: proc(value: i64, text := "") -> Multiple_Of_I64 {
	return Multiple_Of_I64{value = value, msg = text}
}

// prefix builds a string prefix step.
prefix :: proc(value: string, text := "") -> Prefix {
	return Prefix{value = value, msg = text}
}

// suffix builds a string suffix step.
suffix :: proc(value: string, text := "") -> Suffix {
	return Suffix{value = value, msg = text}
}

// contains builds a substring presence step.
contains :: proc(value: string, text := "") -> Contains {
	return Contains{value = value, msg = text}
}

// one_of builds a fixed choice membership step.
one_of :: proc(choices: []string, text := "") -> One_Of {
	return One_Of{choices = choices, msg = text}
}

// default_str builds a string default step.
default_str :: proc(value: string) -> Default_Str {
	return Default_Str{value = value}
}

// default_i64 builds a signed integer default step.
default_i64 :: proc(value: i64) -> Default_I64 {
	return Default_I64{value = value}
}

// default_u64 builds an unsigned integer default step without ambiguity.
default_u64 :: proc(value: u64) -> Default_U64 {
	return Default_U64{value = value}
}

// default_f64 builds a float default step.
default_f64 :: proc(value: f64) -> Default_F64 {
	return Default_F64{value = value}
}

// default_bool builds a boolean default step.
default_bool :: proc(value: bool) -> Default_Bool {
	return Default_Bool{value = value}
}

// default selects the string, signed, float or boolean default builder.
default :: proc {
	default_str,
	default_i64,
	default_f64,
	default_bool,
}

// check_str builds a custom string predicate step.
check_str :: proc(fn: proc(s: string) -> bool, text := "") -> Check_Str {
	return Check_Str{fn = fn, msg = text}
}

// check_i64 builds a custom signed integer predicate step.
check_i64 :: proc(fn: proc(v: i64) -> bool, text := "") -> Check_I64 {
	return Check_I64{fn = fn, msg = text}
}

// check_u64 builds a custom unsigned integer predicate step.
check_u64 :: proc(fn: proc(v: u64) -> bool, text := "") -> Check_U64 {
	return Check_U64{fn = fn, msg = text}
}

// check_f64 builds a custom float predicate step.
check_f64 :: proc(fn: proc(v: f64) -> bool, text := "") -> Check_F64 {
	return Check_F64{fn = fn, msg = text}
}

// check_bool builds a custom boolean predicate step.
check_bool :: proc(fn: proc(v: bool) -> bool, text := "") -> Check_Bool {
	return Check_Bool{fn = fn, msg = text}
}

// check selects the predicate builder matching the predicate parameter type.
check :: proc {
	check_str,
	check_i64,
	check_u64,
	check_f64,
	check_bool,
}

// str builds a targetless string rule.
str :: proc(name: string, steps: ..Str_Step) -> Field {
	spec: Str_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .String, spec = spec}
}

// bool_rule builds a targetless boolean rule.
bool_rule :: proc(name: string, steps: ..Bool_Step) -> Field {
	spec: Bool_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .Bool, spec = spec}
}

// i8_rule builds a targetless i8 rule.
i8_rule :: proc(name: string, steps: ..Int_Step) -> Field {
	spec: Int_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .I8, spec = spec}
}

// i16_rule builds a targetless i16 rule.
i16_rule :: proc(name: string, steps: ..Int_Step) -> Field {
	spec: Int_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .I16, spec = spec}
}

// i32_rule builds a targetless i32 rule.
i32_rule :: proc(name: string, steps: ..Int_Step) -> Field {
	spec: Int_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .I32, spec = spec}
}

// i64_rule builds a targetless i64 rule.
i64_rule :: proc(name: string, steps: ..Int_Step) -> Field {
	spec: Int_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .I64, spec = spec}
}

// int_rule builds a targetless int rule.
int_rule :: proc(name: string, steps: ..Int_Step) -> Field {
	spec: Int_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .Int, spec = spec}
}

// u8_rule builds a targetless u8 rule.
u8_rule :: proc(name: string, steps: ..Uint_Step) -> Field {
	spec: Uint_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .U8, spec = spec}
}

// u16_rule builds a targetless u16 rule.
u16_rule :: proc(name: string, steps: ..Uint_Step) -> Field {
	spec: Uint_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .U16, spec = spec}
}

// u32_rule builds a targetless u32 rule.
u32_rule :: proc(name: string, steps: ..Uint_Step) -> Field {
	spec: Uint_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .U32, spec = spec}
}

// u64_rule builds a targetless u64 rule.
u64_rule :: proc(name: string, steps: ..Uint_Step) -> Field {
	spec: Uint_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .U64, spec = spec}
}

// uint_rule builds a targetless uint rule.
uint_rule :: proc(name: string, steps: ..Uint_Step) -> Field {
	spec: Uint_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .Uint, spec = spec}
}

// f32_rule builds a targetless f32 rule.
f32_rule :: proc(name: string, steps: ..Float_Step) -> Field {
	spec: Float_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .F32, spec = spec}
}

// f64_rule builds a targetless f64 rule.
f64_rule :: proc(name: string, steps: ..Float_Step) -> Field {
	spec: Float_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .F64, spec = spec}
}

// array_str builds a targetless string-array rule.
array_str :: proc(name: string, steps: ..Str_Array_Step) -> Field {
	spec: Str_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .Array_Of_Pure, spec = spec}
}

// array_i64 builds a targetless i64-array rule.
array_i64 :: proc(name: string, steps: ..Int_Array_Step) -> Field {
	spec: Int_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .Array_Of_Pure, spec = spec}
}

// array_u64 builds a targetless u64-array rule.
array_u64 :: proc(name: string, steps: ..Uint_Array_Step) -> Field {
	spec: Uint_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .Array_Of_Pure, spec = spec}
}

// array_f64 builds a targetless f64-array rule.
array_f64 :: proc(name: string, steps: ..Float_Array_Step) -> Field {
	spec: Float_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .Array_Of_Pure, spec = spec}
}

// array_bool builds a targetless boolean-array rule.
array_bool :: proc(name: string, steps: ..Bool_Array_Step) -> Field {
	spec: Bool_Array_Spec
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .Array_Of_Pure, spec = spec}
}

// object builds a targetless nested object rule with child fields.
object :: proc(name: string, children: []Field, steps: ..Object_Step) -> Field {
	spec: Object_Spec
	spec.children = children
	pack_steps(&spec.steps, steps)
	return Field{name = name, kind = .Object, spec = spec}
}
