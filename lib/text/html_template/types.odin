// Safe, precompiled HTML templates for server pages.
package html_template

import "base:runtime"

// Trusted HTML that render writes without escaping.
Safe_Html :: distinct string

// Error_Kind names a startup template error.
Error_Kind :: enum u8 {
	None,
	Syntax,
	Duplicate_Name,
	Unknown_Template,
	Unknown_Layout,
	Unknown_Field,
	Unknown_Block,
	Wrong_Type,
	Unsafe_Place,
	Place_Mismatch,
	Include_Cycle,
	Layout_Cycle,
	Depth_Limit,
	Invalid_Extends,
	Out_Of_Memory,
}

// Error describes a template problem with its location.
Error :: struct {
	kind: Error_Kind,
	template: string,
	line: int,
	column: int,
	detail: string,
}

// Template_Entry is one named template source owned by a Set.
Template_Entry :: struct {
	name: string,
	source: string,
}

// Set holds named templates. It is read-only after templates are added.
Set :: struct {
	allocator: runtime.Allocator,
	templates: [dynamic]Template_Entry,
}

// View is one template resolved and type-checked for data type T.
View :: struct($T: typeid) {
	ops: [dynamic]Op,
	paths: [dynamic]Path_Info,
	steps: [dynamic]Path_Step,
	text: [dynamic]u8,
	allocator: runtime.Allocator,
	estimate: int,
}

// Op_Kind names a render operation.
Op_Kind :: enum u8 {
	Text,
	Value,
	Jump,
	Cond_Jump,
	Each_Begin,
	Each_Next,
	Each_End,
}

// Value_Mode selects escaping for one value.
Value_Mode :: enum u8 {
	Text,
	Attr,
	Url_Start,
	Url_Path,
	Url_Query,
	Url_Scheme_Open,
	Url_Slash_Prefix,
	Json,
}

// Op is one flat render instruction.
Op :: struct {
	kind: Op_Kind,
	mode: Value_Mode,
	flags: u8,
	path: u32,
	text_off: u32,
	text_len: u32,
	target: u32,
	target2: u32,
}

// Path_Root names where a path starts.
Path_Root :: enum u8 {
	Data,
	Item,
	Index,
}

// Path_Kind names what a path is compiled for.
Path_Kind :: enum u8 {
	Value,
	Condition,
	List,
	Json,
}

// Leaf_Kind is the scalar kind a value path ends at.
Leaf_Kind :: enum u8 {
	String,
	Safe_Html,
	Bool,
	Int,
	Float,
	Enum,
}

// Cond_Kind is the type kind a condition tests.
Cond_Kind :: enum u8 {
	Bool,
	Int,
	Float,
	String,
	List,
	Pointer,
	Present,
}

// List_Kind is the container kind a loop iterates.
List_Kind :: enum u8 {
	Slice,
	Dynamic,
	Array,
}

// Path_Step_Kind names one runtime path step.
Path_Step_Kind :: enum u8 {
	Deref,
	Maybe,
}

// Path_Step is one runtime pointer or optional unwrap.
Path_Step :: struct {
	kind: Path_Step_Kind,
	pure: bool,
	tag_size: u8,
	offset: uintptr,
	tag_offset: uintptr,
}

// Path_Info is one compiled path lookup descriptor.
Path_Info :: struct {
	kind: Path_Kind,
	root: Path_Root,
	leaf: Leaf_Kind,
	cond: Cond_Kind,
	list_kind: List_Kind,
	leaf_signed: bool,
	depth: u16,
	step_start: u32,
	step_count: u16,
	leaf_size: u8,
	float_bits: u8,
	final_offset: uintptr,
	elem_size: int,
	fixed_len: int,
	enum_info: ^runtime.Type_Info_Enum,
	json_type: ^runtime.Type_Info,
	list_elem: ^runtime.Type_Info,
}

// MAX_NESTING is the fixed include, layout and loop depth limit.
MAX_NESTING :: 64
