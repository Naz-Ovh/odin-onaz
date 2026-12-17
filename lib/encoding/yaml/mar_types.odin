// Public options, errors, and custom-hook types for YAML marshal/unmarshal.
package yaml

import "base:runtime"
import "core:strings"
import "onaz:encoding/codec"

MAX_ERROR_PATH :: codec.MAX_ERROR_PATH

// Custom_Marshaler writes a custom YAML representation directly into b.
Custom_Marshaler :: #type proc(b: ^strings.Builder, v: any, opts: ^Marshal_Options) -> Marshal_Error

// Custom_Marshal_Entry pairs a typeid with a custom YAML marshaler callback.
Custom_Marshal_Entry :: struct {
	id: typeid,
	fn: Custom_Marshaler,
}

// Custom_Unmarshaler decodes node in tree into dst using alloc.
Custom_Unmarshaler :: #type proc(
	tree: ^Tree,
	node: Node_Id,
	dst: any,
	alloc: runtime.Allocator,
) -> Unmarshal_Error

// Custom_Unmarshal_Entry pairs a typeid with a custom YAML unmarshaler callback.
Custom_Unmarshal_Entry :: struct {
	id: typeid,
	fn: Custom_Unmarshaler,
}

// Marshal_Options configures YAML marshaling formatting.
Marshal_Options :: struct {
	use_enum_names:    bool,
	sort_maps_by_key:  bool,
	omit_empty_all:    bool,
	indent:            int,
	custom_marshalers: []Custom_Marshal_Entry,
}

MARSHAL_DEFAULT :: Marshal_Options{
	use_enum_names = true,
	indent         = 2,
}

// Marshal_Error classifies YAML marshaling failures.
Marshal_Error :: enum u8 {
	None = 0,
	Unsupported_Type,
	Invalid_Key,
	Out_Of_Memory,
}

// Unmarshal_Options configures YAML unmarshaling behavior.
Unmarshal_Options :: struct {
	disallow_unknown_fields: bool,
	max_depth:               u32,
	custom_unmarshalers:     []Custom_Unmarshal_Entry,
	// max_alias_nodes overrides Parse_Opts.max_alias_nodes when non-zero.
	max_alias_nodes:         u32,
}

UNMARSHAL_DEFAULT :: Unmarshal_Options{}

// Unmarshal_Error_Kind classifies YAML unmarshaling failures.
Unmarshal_Error_Kind :: codec.Unmarshal_Error_Kind

// Unmarshal_Error describes a YAML unmarshaling failure with line/col and path.
Unmarshal_Error :: codec.Unmarshal_Error

// unmarshal_error_path returns the formatted field path (e.g. "mirrors[1].weight").
@(require_results)
unmarshal_error_path :: proc(err: ^Unmarshal_Error) -> string {
	return codec.unmarshal_error_path(err)
}
