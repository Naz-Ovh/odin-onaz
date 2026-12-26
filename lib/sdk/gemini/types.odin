// Public types, errors and owned value destructors for onaz:sdk/gemini.
package gemini

import "base:runtime"
import "onaz:net/http"

DEFAULT_BASE_URL :: "https://generativelanguage.googleapis.com/v1beta"

Error :: enum u8 {
	None,
	Invalid_Argument,
	Http_Error,
	Sse_Error,
	Api_Error,
	Invalid_Json,
	Closed,
	Eof,
	Out_Of_Memory,
}

// Config holds credentials and transport settings. Strings are copied by
// client_init; extra_headers and http_options are borrowed for the client's
// lifetime.
Config :: struct {
	api_key:             string,
	base_url:            string,
	extra_headers:       []http.Header,
	http_options:        http.Options,
	no_connection_reuse: bool,
}

// Client is a configured Gemini REST client. Zero value is valid but unusable
// until client_init succeeds.
Client :: struct {
	config:     Config,
	pool:       http.Pool, // internally locked; concurrent requests may share a Client with per-thread allocators.
	allocator:  runtime.Allocator,
	owned_key:  []u8,
	owned_base: []u8,
	owns_pool:  bool,
}

// Api_Error_Info is the parsed Google API error envelope. Release owned
// strings with api_error_destroy.
Api_Error_Info :: struct {
	code:        int,
	message:     string,
	status:      string,
	http_status: u16,
	allocator:   runtime.Allocator,
}

// Raw_Response is the status, copied headers and owned body from do_request.
Raw_Response :: struct {
	status:         u16,
	headers:        []http.Header,
	body:           []u8,
	allocator:      runtime.Allocator,
	header_storage: []u8,
}

Inline_Data :: struct {
	mime_type: string,
	data:      string,
}

// args is a raw JSON object string, e.g. `{"city":"Oslo"}`.
Function_Call :: struct {
	name: string,
	args: string,
}

// response is a raw JSON object string returned to the model.
Function_Response :: struct {
	name:     string,
	response: string,
}

// parameters is a raw JSON schema object string (empty omits the field).
Function_Declaration :: struct {
	name:        string,
	description: string,
	parameters:  string,
}

Part :: struct {
	text:              string,
	inline_data:       Maybe(Inline_Data),
	function_call:     Maybe(Function_Call),
	function_response: Maybe(Function_Response),
}

Content :: struct {
	role:  string,
	parts: []Part,
}

Function_Calling_Config :: struct {
	mode:                    string,
	allowed_function_names:  []string,
}

Tool_Config :: struct {
	function_calling_config: Maybe(Function_Calling_Config),
}

Tool :: struct {
	function_declarations: []Function_Declaration,
}

Generation_Config :: struct {
	temperature:           Maybe(f64),
	top_p:                 Maybe(f64),
	top_k:                 Maybe(int),
	candidate_count:       Maybe(int),
	max_output_tokens:     Maybe(int),
	stop_sequences:        []string,
	response_mime_type:    string,
	response_schema:       string,
	presence_penalty:      Maybe(f64),
	frequency_penalty:     Maybe(f64),
	seed:                  Maybe(int),
	response_logprobs:     Maybe(bool),
}

Generate_Request :: struct {
	contents:           []Content,
	system_instruction: Maybe(Content),
	tools:              []Tool,
	tool_config:        Maybe(Tool_Config),
	generation_config:  Maybe(Generation_Config),
}

Candidate :: struct {
	content:       Content,
	finish_reason: string,
	index:         Maybe(int),
	token_count:   Maybe(int),
	avg_logprobs:  Maybe(f64),
}

Usage_Metadata :: struct {
	prompt_token_count:          int,
	candidates_token_count:      int,
	total_token_count:           int,
	cached_content_token_count:  int,
	thoughts_token_count:        int,
}

Generate_Response :: struct {
	candidates:     []Candidate,
	usage_metadata: Maybe(Usage_Metadata),
	model_version:  string,
	response_id:    string,
	allocator:      runtime.Allocator,
}

// Embed_Request follows the v1beta embedContent request shape.
Embed_Request :: struct {
	model:                 string,
	content:               Content,
	task_type:             string,
	title:                 string,
	output_dimensionality: Maybe(int),
}

Embed_Response :: struct {
	values:    []f64,
	allocator: runtime.Allocator,
}

Model :: struct {
	name:                          string,
	display_name:                  string,
	description:                   string,
	version:                       string,
	input_token_limit:             int,
	output_token_limit:            int,
	supported_generation_methods:  []string,
}

List_Models_Response :: struct {
	models:          []Model,
	next_page_token: string,
	allocator:       runtime.Allocator,
}

free_owned_string :: proc (text: string, allocator: runtime.Allocator) {
	if len(text) > 0 && raw_data(text) != nil {
		runtime.delete(text, allocator)
	}
}

part_destroy :: proc (part: ^Part, allocator: runtime.Allocator) {
	if part == nil { return }
	free_owned_string(part.text, allocator)
	if data, ok := part.inline_data.?; ok {
		free_owned_string(data.mime_type, allocator)
		free_owned_string(data.data, allocator)
	}
	if call, ok := part.function_call.?; ok {
		free_owned_string(call.name, allocator)
		free_owned_string(call.args, allocator)
	}
	if response, ok := part.function_response.?; ok {
		free_owned_string(response.name, allocator)
		free_owned_string(response.response, allocator)
	}
	part^ = {}
}

content_destroy :: proc (content: ^Content, allocator: runtime.Allocator) {
	if content == nil { return }
	free_owned_string(content.role, allocator)
	for i in 0 ..< len(content.parts) {
		part_destroy(&content.parts[i], allocator)
	}
	if content.parts != nil {
		runtime.delete(content.parts, allocator)
	}
	content^ = {}
}

candidate_destroy :: proc (cand: ^Candidate, allocator: runtime.Allocator) {
	if cand == nil { return }
	content_destroy(&cand.content, allocator)
	free_owned_string(cand.finish_reason, allocator)
	cand^ = {}
}

generate_response_destroy :: proc (resp: ^Generate_Response) {
	if resp == nil { return }
	allocator := resp.allocator
	for i in 0 ..< len(resp.candidates) {
		candidate_destroy(&resp.candidates[i], allocator)
	}
	if resp.candidates != nil {
		runtime.delete(resp.candidates, allocator)
	}
	free_owned_string(resp.model_version, allocator)
	free_owned_string(resp.response_id, allocator)
	resp^ = Generate_Response{allocator = allocator}
}

embed_response_destroy :: proc (resp: ^Embed_Response) {
	if resp == nil { return }
	allocator := resp.allocator
	if resp.values != nil {
		runtime.delete(resp.values, allocator)
	}
	resp^ = Embed_Response{allocator = allocator}
}

model_destroy :: proc (model: ^Model, allocator: runtime.Allocator) {
	if model == nil { return }
	free_owned_string(model.name, allocator)
	free_owned_string(model.display_name, allocator)
	free_owned_string(model.description, allocator)
	free_owned_string(model.version, allocator)
	for method in model.supported_generation_methods {
		free_owned_string(method, allocator)
	}
	if model.supported_generation_methods != nil {
		runtime.delete(model.supported_generation_methods, allocator)
	}
	model^ = {}
}

list_models_response_destroy :: proc (resp: ^List_Models_Response) {
	if resp == nil { return }
	allocator := resp.allocator
	for i in 0 ..< len(resp.models) {
		model_destroy(&resp.models[i], allocator)
	}
	if resp.models != nil {
		runtime.delete(resp.models, allocator)
	}
	free_owned_string(resp.next_page_token, allocator)
	resp^ = List_Models_Response{allocator = allocator}
}

api_error_destroy :: proc (info: ^Api_Error_Info) {
	if info == nil { return }
	allocator := info.allocator
	free_owned_string(info.message, allocator)
	free_owned_string(info.status, allocator)
	info^ = Api_Error_Info{allocator = allocator}
}

raw_response_destroy :: proc (res: ^Raw_Response) {
	if res == nil { return }
	allocator := res.allocator
	if res.body != nil {
		runtime.delete(res.body, allocator)
	}
	if res.header_storage != nil {
		runtime.delete(res.header_storage, allocator)
	}
	if res.headers != nil {
		runtime.delete(res.headers, allocator)
	}
	res^ = Raw_Response{allocator = allocator}
}
