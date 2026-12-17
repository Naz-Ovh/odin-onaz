package mcp

// Public contracts for the Model Context Protocol (MCP) 2025-03-26 client
// and server package.

// PROTOCOL_VERSION is the MCP protocol revision implemented by this package.
PROTOCOL_VERSION :: "2025-03-26"

// Error is the result code of every fallible MCP operation. None is success.
Error :: enum u8 {
	None,
	Invalid_Argument,
	Invalid_Json,
	Protocol_Error,
	Rpc_Error,
	Method_Not_Found,
	Invalid_Params,
	Http_Error,
	Sse_Error,
	Closed,
	Eof,
	Out_Of_Memory,
}

// Prompt_Arg describes one argument accepted by a prompt.
Prompt_Arg :: struct {
	name:        string,
	description: string,
	required:    bool,
}

// Tool_Handler writes one raw JSON result value into out and returns an error
// only when it cannot produce a result. arguments_json is a valid JSON object.
Tool_Handler :: proc(user_data: rawptr, arguments_json: []u8, out: ^[dynamic]u8) -> Error

// Resource_Handler writes one raw JSON result value into out for uri.
Resource_Handler :: proc(user_data: rawptr, uri: string, out: ^[dynamic]u8) -> Error

// Prompt_Handler writes one raw JSON result value into out. arguments_json is
// a valid JSON object.
Prompt_Handler :: proc(user_data: rawptr, arguments_json: []u8, out: ^[dynamic]u8) -> Error

// Tool_Def registers one MCP tool. Strings are borrowed for the server
// lifetime; input_schema_json must be a JSON object (empty defaults to one).
Tool_Def :: struct {
	name:              string,
	description:       string,
	input_schema_json: string,
	handler:           Tool_Handler,
	user_data:         rawptr,
}

// Resource_Def registers one MCP resource. Strings are borrowed for the
// server lifetime.
Resource_Def :: struct {
	uri:         string,
	name:        string,
	description: string,
	mime_type:   string,
	handler:     Resource_Handler,
	user_data:   rawptr,
}

// Prompt_Def registers one MCP prompt. Strings and arguments are borrowed for
// the server lifetime.
Prompt_Def :: struct {
	name:        string,
	description: string,
	arguments:   []Prompt_Arg,
	handler:     Prompt_Handler,
	user_data:   rawptr,
}
