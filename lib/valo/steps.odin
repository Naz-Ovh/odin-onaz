// Step actions, payload structs, step unions and element pipes.
package valo

import "core:container/small_array"

// Str_Action lists built-in string, integer, unsigned, float, bool, array and object actions.
Str_Action :: enum u8 {
	Required,
	Optional,
	Nullable,
	Trim,
	Lower,
	Upper,
	Non_Empty,
	Email,
	Url,
	Uuid,
	Ipv4,
	Ipv6,
	Date_Iso,
	Rfc3339,
	Slug,
	Semver,
	Hex,
	Digits,
	Alpha,
	Alnum,
}

Int_Action :: enum u8 {
	Required,
	Optional,
	Nullable,
	Positive,
	Non_Negative,
	Negative,
}

Uint_Action :: enum u8 {
	Required,
	Optional,
	Nullable,
	Positive,
}

Float_Action :: enum u8 {
	Required,
	Optional,
	Nullable,
	Finite,
	Positive,
	Non_Negative,
	Negative,
}

Bool_Action :: enum u8 {
	Required,
	Optional,
	Nullable,
	Must_Be_True,
	Must_Be_False,
}

Array_Action :: enum u8 {
	Required,
	Optional,
	Nullable,
	Non_Empty,
	Unique,
}

Object_Action :: enum u8 {
	Required,
	Optional,
	Nullable,
	Strict,
}

// Step_Msg replaces the message of the previous step when non-empty.
Step_Msg :: struct {
	msg: string,
}

// Type_Msg replaces the type-mismatch message when non-empty.
Type_Msg :: struct {
	msg: string,
}

// Required_Msg supplies a custom required message for the required step.
Required_Msg :: struct {
	msg: string,
}

// Email_Msg, Url_Msg and Uuid_Msg supply custom format messages.
Email_Msg :: struct {
	msg: string,
}

Url_Msg :: struct {
	msg: string,
}

Uuid_Msg :: struct {
	msg: string,
}

Min_I64 :: struct {
	value: i64,
	msg:   string,
}

Max_I64 :: struct {
	value: i64,
	msg:   string,
}

Range_I64 :: struct {
	min: i64,
	max: i64,
	msg: string,
}

Exact_Len :: struct {
	value: int,
	msg:   string,
}

Gt_I64 :: struct {
	value: i64,
	msg:   string,
}

Lt_I64 :: struct {
	value: i64,
	msg:   string,
}

Multiple_Of_I64 :: struct {
	value: i64,
	msg:   string,
}

Min_U64 :: struct {
	value: u64,
	msg:   string,
}

Max_U64 :: struct {
	value: u64,
	msg:   string,
}

Range_U64 :: struct {
	min: u64,
	max: u64,
	msg: string,
}

Min_F64 :: struct {
	value: f64,
	msg:   string,
}

Max_F64 :: struct {
	value: f64,
	msg:   string,
}

Range_F64 :: struct {
	min: f64,
	max: f64,
	msg: string,
}

Gt_F64 :: struct {
	value: f64,
	msg:   string,
}

Lt_F64 :: struct {
	value: f64,
	msg:   string,
}

Prefix :: struct {
	value: string,
	msg:   string,
}

Suffix :: struct {
	value: string,
	msg:   string,
}

Contains :: struct {
	value: string,
	msg:   string,
}

One_Of :: struct {
	choices: []string,
	msg:     string,
}

Default_Str :: struct {
	value: string,
}

Default_I64 :: struct {
	value: i64,
}

Default_U64 :: struct {
	value: u64,
}

Default_F64 :: struct {
	value: f64,
}

Default_Bool :: struct {
	value: bool,
}

Check_Str :: struct {
	fn:  proc(s: string) -> bool,
	msg: string,
}

Check_I64 :: struct {
	fn:  proc(v: i64) -> bool,
	msg: string,
}

Check_U64 :: struct {
	fn:  proc(v: u64) -> bool,
	msg: string,
}

Check_F64 :: struct {
	fn:  proc(v: f64) -> bool,
	msg: string,
}

Check_Bool :: struct {
	fn:  proc(v: bool) -> bool,
	msg: string,
}

// Str_Step is one step in a string pipe; bare .Enum values select Str_Action.
Str_Step :: union {
	Str_Action,
	Step_Msg,
	Type_Msg,
	Required_Msg,
	Email_Msg,
	Url_Msg,
	Uuid_Msg,
	Min_I64,
	Max_I64,
	Range_I64,
	Exact_Len,
	Prefix,
	Suffix,
	Contains,
	One_Of,
	Default_Str,
	Check_Str,
}

// Int_Step is one step in a signed integer pipe.
Int_Step :: union {
	Int_Action,
	Step_Msg,
	Type_Msg,
	Required_Msg,
	Min_I64,
	Max_I64,
	Range_I64,
	Gt_I64,
	Lt_I64,
	Multiple_Of_I64,
	Default_I64,
	Check_I64,
}

// Uint_Step is one step in an unsigned integer pipe.
Uint_Step :: union {
	Uint_Action,
	Step_Msg,
	Type_Msg,
	Required_Msg,
	Min_I64,
	Max_I64,
	Range_I64,
	Gt_I64,
	Lt_I64,
	Multiple_Of_I64,
	Min_U64,
	Max_U64,
	Range_U64,
	Default_I64,
	Default_U64,
	Check_U64,
}

// Float_Step is one step in a float pipe; signed entries accept untyped literals.
Float_Step :: union {
	Float_Action,
	Step_Msg,
	Type_Msg,
	Required_Msg,
	Min_I64,
	Max_I64,
	Range_I64,
	Gt_I64,
	Lt_I64,
	Multiple_Of_I64,
	Min_F64,
	Max_F64,
	Range_F64,
	Gt_F64,
	Lt_F64,
	Default_I64,
	Default_F64,
	Check_F64,
}

// Bool_Step is one step in a boolean pipe.
Bool_Step :: union {
	Bool_Action,
	Step_Msg,
	Type_Msg,
	Required_Msg,
	Default_Bool,
	Check_Bool,
}

// Array_Step is one step in a struct-array pipe.
Array_Step :: union {
	Array_Action,
	Step_Msg,
	Type_Msg,
	Required_Msg,
	Min_I64,
	Max_I64,
	Range_I64,
	Exact_Len,
}

// Object_Step is one step in an object pipe.
Object_Step :: union {
	Object_Action,
	Step_Msg,
	Type_Msg,
	Required_Msg,
}

// Each_Str and siblings hold element steps inline to avoid dangling slices.
Each_Str :: struct {
	steps: small_array.Small_Array(MAX_INLINE_STEPS, Str_Step),
}

Each_Int :: struct {
	steps: small_array.Small_Array(MAX_INLINE_STEPS, Int_Step),
}

Each_Uint :: struct {
	steps: small_array.Small_Array(MAX_INLINE_STEPS, Uint_Step),
}

Each_Float :: struct {
	steps: small_array.Small_Array(MAX_INLINE_STEPS, Float_Step),
}

Each_Bool :: struct {
	steps: small_array.Small_Array(MAX_INLINE_STEPS, Bool_Step),
}

// Str_Array_Step and siblings describe array-level and element-level steps.
Str_Array_Step :: union {
	Array_Action,
	Step_Msg,
	Type_Msg,
	Required_Msg,
	Min_I64,
	Max_I64,
	Range_I64,
	Exact_Len,
	Each_Str,
}

Int_Array_Step :: union {
	Array_Action,
	Step_Msg,
	Type_Msg,
	Required_Msg,
	Min_I64,
	Max_I64,
	Range_I64,
	Exact_Len,
	Each_Int,
}

Uint_Array_Step :: union {
	Array_Action,
	Step_Msg,
	Type_Msg,
	Required_Msg,
	Min_I64,
	Max_I64,
	Range_I64,
	Exact_Len,
	Each_Uint,
}

Float_Array_Step :: union {
	Array_Action,
	Step_Msg,
	Type_Msg,
	Required_Msg,
	Min_I64,
	Max_I64,
	Range_I64,
	Exact_Len,
	Each_Float,
}

Bool_Array_Step :: union {
	Array_Action,
	Step_Msg,
	Type_Msg,
	Required_Msg,
	Min_I64,
	Max_I64,
	Range_I64,
	Exact_Len,
	Each_Bool,
}

// pack_steps copies a variadic slice into inline small-array storage.
@(private)
pack_steps :: proc(dst: ^small_array.Small_Array($N, $T), steps: []T) {
	for s in steps {
		small_array.push_back(dst, s)
	}
}


// each_str copies element steps into an inline pipe wrapper.
each_str :: proc(steps: ..Str_Step) -> Each_Str {
	out: Each_Str
	pack_steps(&out.steps, steps)
	return out
}

// each_int copies element steps into an inline pipe wrapper.
each_int :: proc(steps: ..Int_Step) -> Each_Int {
	out: Each_Int
	pack_steps(&out.steps, steps)
	return out
}

// each_uint copies element steps into an inline pipe wrapper.
each_uint :: proc(steps: ..Uint_Step) -> Each_Uint {
	out: Each_Uint
	pack_steps(&out.steps, steps)
	return out
}

// each_float copies element steps into an inline pipe wrapper.
each_float :: proc(steps: ..Float_Step) -> Each_Float {
	out: Each_Float
	pack_steps(&out.steps, steps)
	return out
}

// each_bool copies element steps into an inline pipe wrapper.
each_bool :: proc(steps: ..Bool_Step) -> Each_Bool {
	out: Each_Bool
	pack_steps(&out.steps, steps)
	return out
}

