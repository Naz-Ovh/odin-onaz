// Public types, errors, owning destructors and zero-init defaults for onaz:sdk/anthropic.
package anthropic
import "base:runtime"
import "onaz:net/http"
import "onaz:net/sse"
DEFAULT_BASE_URL :: "https://api.anthropic.com"
DEFAULT_API_VERSION :: "2023-06-01"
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
// Config configures one client. Strings are copied by client_init; extra_headers
// and http_options are borrowed for the client's lifetime.
Config :: struct {
	api_key:       string,
	base_url:      string,
	api_version:   string,
	beta:          string,
	extra_headers:       []http.Header,
	http_options:        http.Options,
	no_connection_reuse: bool,
}
// Client owns cloned config strings and uses the allocator passed to client_init.
Client :: struct {
	config:    Config,
	pool:      http.Pool, // internally locked; concurrent requests may share a Client with per-thread allocators.
	allocator: runtime.Allocator,
	owns_pool: bool,
}
// Api_Error_Info is one parsed Anthropic error envelope plus HTTP hints.
Api_Error_Info :: struct {
	status:          u16,
	type:            string,
	message:         string,
	request_id:      string,
	retry_after_sec: i64,
	allocator:       runtime.Allocator,
}
// Cache_Control marks a prompt-caching breakpoint (type "ephemeral").
Cache_Control :: struct {
	type: string,
}
CACHE_EPHEMERAL :: Cache_Control{type = "ephemeral"}
// Content_Block models one Anthropic text, tool_use, tool_result, thinking or
// redacted_thinking content block. input_json is raw JSON object text.
Content_Block :: struct {
	type:           string,
	text:           string,
	id:             string,
	name:           string,
	input_json:     string,
	tool_use_id:    string,
	content:        string,
	content_blocks: []Content_Block,
	is_error:       bool,
	thinking:       string,
	signature:      string,
	data:           string,
	cache_control:  Cache_Control,
}
// Message is one request message. blocks takes precedence over content when non-empty.
Message :: struct {
	role:    string,
	content: string,
	blocks:  []Content_Block,
}
// Tool_Def defines one custom tool; input_schema is raw JSON object text.
Tool_Def :: struct {
	name:          string,
	description:   string,
	input_schema:  string,
	cache_control: Cache_Control,
}
// Tool_Choice selects automatic, any, named or disabled tool use.
Tool_Choice :: struct {
	type:                      string,
	name:                      string,
	disable_parallel_tool_use: Maybe(bool),
}
// Thinking_Config enables extended thinking in a request.
Thinking_Config :: struct {
	type:          string,
	budget_tokens: Maybe(i64),
}
// Message_Request is the POST /v1/messages request body.
Message_Request :: struct {
	model:          string,
	max_tokens:     i64,
	system:         string,
	system_blocks:  []Content_Block,
	messages:       []Message,
	tools:          []Tool_Def,
	tool_choice:    Tool_Choice,
	temperature:    Maybe(f64),
	top_p:          Maybe(f64),
	top_k:          Maybe(i64),
	stop_sequences: []string,
	stream:         bool,
	thinking:       Maybe(Thinking_Config),
}
// Usage carries Anthropic input, output and prompt-cache token counts.
Usage :: struct {
	input_tokens:                i64,
	output_tokens:               i64,
	cache_creation_input_tokens: i64,
	cache_read_input_tokens:     i64,
}
// Message_Response is one parsed Messages API response.
Message_Response :: struct {
	id:            string,
	type:          string,
	role:          string,
	model:         string,
	stop_reason:   string,
	stop_sequence: string,
	content:       []Content_Block,
	usage:         Usage,
	has_usage:     bool,
	allocator:     runtime.Allocator,
}
// Stream_Event_Kind is the typed Anthropic SSE event kind.
Stream_Event_Kind :: enum u8 {
	Message_Start,
	Content_Block_Start,
	Content_Block_Delta,
	Content_Block_Stop,
	Message_Delta,
	Message_Stop,
	Ping,
	Error,
	Unknown,
}
// Stream_Event is one fully decoded Anthropic SSE event; release with
// stream_event_destroy.
Stream_Event :: struct {
	kind:           Stream_Event_Kind,
	message:        Message_Response,
	index:          int,
	content_block:  Content_Block,
	delta_type:     string,
	text:           string,
	partial_json:   string,
	thinking:       string,
	signature:      string,
	stop_reason:    string,
	stop_sequence:  string,
	usage:          Usage,
	has_usage:      bool,
	api_error:      Api_Error_Info,
	has_api_error:  bool,
	allocator:      runtime.Allocator,
}
// Message_Stream is one open streaming POST /v1/messages connection.
Message_Stream :: struct {
	res:       http.Result,
	parser:    sse.Parser,
	status:    u16,
	allocator: runtime.Allocator,
	closed:    bool,
	done:      bool,
}
// Model_Info is one entry from GET /v1/models.
Model_Info :: struct {
	type:         string,
	id:           string,
	display_name: string,
	created_at:   string,
}
// Models_Response is the owned result of list_models; release with
// models_response_destroy.
Models_Response :: struct {
	data:      []Model_Info,
	has_more:  bool,
	first_id:  string,
	last_id:   string,
	allocator: runtime.Allocator,
}
// List_Models_Params filters GET /v1/models. Zero fields are omitted.
List_Models_Params :: struct {
	limit:     int,
	after_id:  string,
	before_id: string,
}
// Raw_Response is the status, copied headers and owned body from do_request;
// release with raw_response_destroy.
Raw_Response :: struct {
	status:         u16,
	headers:        []http.Header,
	header_storage: []u8,
	body:           []u8,
	allocator:      runtime.Allocator,
}
@(private) resolve_allocator :: proc(allocator: runtime.Allocator) -> runtime.Allocator {
	if allocator.procedure == nil { return context.allocator }
	return allocator
}
@(require_results) clone_owned_string :: proc(text: string, allocator: runtime.Allocator) -> (out: string, err: Error) {
	if len(text) == 0 { return "", .None }
	buf, aerr := make([]u8, len(text), allocator)
	if aerr != nil { return "", .Out_Of_Memory }
	copy(buf, transmute([]u8)text)
	return string(buf), .None
}
free_owned_string :: proc(text: string, allocator: runtime.Allocator) {
	if len(text) > 0 && raw_data(text) != nil { runtime.delete(text, allocator) }
}
replace_owned_string :: proc(dst: ^string, value: string, allocator: runtime.Allocator) {
	free_owned_string(dst^, allocator)
	dst^ = value
}
api_error_destroy :: proc(info: ^Api_Error_Info) {
	if info == nil { return }
	alloc := resolve_allocator(info.allocator)
	free_owned_string(info.type, alloc)
	free_owned_string(info.message, alloc)
	free_owned_string(info.request_id, alloc)
	info^ = Api_Error_Info{allocator = alloc}
}
content_block_destroy :: proc(block: ^Content_Block, allocator: runtime.Allocator) {
	if block == nil { return }
	free_owned_string(block.type, allocator)
	free_owned_string(block.text, allocator)
	free_owned_string(block.id, allocator)
	free_owned_string(block.name, allocator)
	free_owned_string(block.input_json, allocator)
	free_owned_string(block.tool_use_id, allocator)
	free_owned_string(block.content, allocator)
	free_owned_string(block.thinking, allocator)
	free_owned_string(block.signature, allocator)
	free_owned_string(block.data, allocator)
	free_owned_string(block.cache_control.type, allocator)
	for i in 0 ..< len(block.content_blocks) { content_block_destroy(&block.content_blocks[i], allocator) }
	if raw_data(block.content_blocks) != nil { runtime.delete(block.content_blocks, allocator) }
	block^ = {}
}
message_response_destroy :: proc(resp: ^Message_Response) {
	if resp == nil { return }
	alloc := resolve_allocator(resp.allocator)
	free_owned_string(resp.id, alloc)
	free_owned_string(resp.type, alloc)
	free_owned_string(resp.role, alloc)
	free_owned_string(resp.model, alloc)
	free_owned_string(resp.stop_reason, alloc)
	free_owned_string(resp.stop_sequence, alloc)
	for i in 0 ..< len(resp.content) { content_block_destroy(&resp.content[i], alloc) }
	if raw_data(resp.content) != nil { runtime.delete(resp.content, alloc) }
	resp^ = Message_Response{allocator = alloc}
}
stream_event_destroy :: proc(ev: ^Stream_Event) {
	if ev == nil { return }
	alloc := resolve_allocator(ev.allocator)
	message_response_destroy(&ev.message)
	content_block_destroy(&ev.content_block, alloc)
	free_owned_string(ev.delta_type, alloc)
	free_owned_string(ev.text, alloc)
	free_owned_string(ev.partial_json, alloc)
	free_owned_string(ev.thinking, alloc)
	free_owned_string(ev.signature, alloc)
	free_owned_string(ev.stop_reason, alloc)
	free_owned_string(ev.stop_sequence, alloc)
	api_error_destroy(&ev.api_error)
	ev^ = Stream_Event{allocator = alloc}
}
models_response_destroy :: proc(resp: ^Models_Response) {
	if resp == nil { return }
	alloc := resolve_allocator(resp.allocator)
	for i in 0 ..< len(resp.data) {
		free_owned_string(resp.data[i].type, alloc)
		free_owned_string(resp.data[i].id, alloc)
		free_owned_string(resp.data[i].display_name, alloc)
		free_owned_string(resp.data[i].created_at, alloc)
	}
	if raw_data(resp.data) != nil { runtime.delete(resp.data, alloc) }
	free_owned_string(resp.first_id, alloc)
	free_owned_string(resp.last_id, alloc)
	resp^ = Models_Response{allocator = alloc}
}
raw_response_destroy :: proc(res: ^Raw_Response) {
	if res == nil { return }
	alloc := resolve_allocator(res.allocator)
	if res.body != nil { runtime.delete(res.body, alloc) }
	if res.header_storage != nil { runtime.delete(res.header_storage, alloc) }
	if res.headers != nil { runtime.delete(res.headers, alloc) }
	res^ = Raw_Response{allocator = alloc}
}
