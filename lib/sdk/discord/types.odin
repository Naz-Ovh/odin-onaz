// Public types, errors, configuration and owned destructors for onaz:sdk/discord.
package discord

import "base:runtime"
import "onaz:net/http"
import "onaz:net/ws"

// DEFAULT_API_URL is the Discord REST v10 base URL.
DEFAULT_API_URL :: "https://discord.com/api/v10"
// DEFAULT_USER_AGENT is sent when Config.user_agent and http_options.user_agent are empty.
DEFAULT_USER_AGENT :: "onaz-discord-sdk/1"

// Error is the result code of every fallible Discord SDK operation.
Error :: enum u8 {
	None,
	Invalid_Argument,
	Http_Error,
	Ws_Error,
	Api_Error,
	Invalid_Json,
	Invalid_Signature,
	Rate_Limited,
	Closed,
	Out_Of_Memory,
}

// Config selects the Discord REST endpoint, bot credentials and HTTP options.
// client_init clones the string fields; http_options stays borrowed.
Config :: struct {
	bot_token:           string,
	base_url:            string,
	user_agent:          string,
	http_options:        http.Options,
	no_connection_reuse: bool,
}

// Client is a configured Discord REST client. The zero value is valid but
// must be initialized with client_init before use.
Client :: struct {
	config:          Config,
	pool:            http.Pool, // internally locked; concurrent requests may share a Client with per-thread allocators.
	allocator:       runtime.Allocator,
	owned_token:     []u8,
	owned_base:      []u8,
	owned_agent:     []u8,
	owns_pool:       bool,
	last_rate_limit: Rate_Limit,
}

// Rate_Limit is the parsed Discord rate-limit metadata of one response.
// bucket is owned by the allocator and released with rate_limit_destroy.
Rate_Limit :: struct {
	limit:       int,
	remaining:   int,
	reset_after: f64,
	bucket:      string,
	global:      bool,
	retry_after: f64,
	allocator:   runtime.Allocator,
}

// Embed_Field is one field inside an Embed. Strings are borrowed.
Embed_Field :: struct {
	name:   string,
	value:  string,
	inline: bool,
}

// Embed is a Discord rich embed request descriptor. All strings and fields
// are borrowed for the duration of the request.
Embed :: struct {
	title:           string,
	description:     string,
	url:             string,
	color:           u32,
	fields:          []Embed_Field,
	footer_text:     string,
	footer_icon_url: string,
	image_url:       string,
	thumbnail_url:   string,
	author_name:     string,
	author_url:      string,
	author_icon_url: string,
	timestamp:       string,
}

// Message_Params carries the message create/edit/webhook payload. Strings and
// embeds are borrowed. username, avatar_url and thread_name apply to webhooks.
Message_Params :: struct {
	content:    string,
	embeds:     []Embed,
	tts:        bool,
	username:   string,
	avatar_url: string,
	thread_name: string,
	flags:      u64,
}

// File_Attachment is one file part for multipart message upload. data is
// borrowed for the duration of the request.
File_Attachment :: struct {
	filename:     string,
	content_type: string,
	data:         []u8,
}

// Message is a decoded Discord message response owned by allocator; release
// it with message_destroy.
Message :: struct {
	id:               string,
	channel_id:       string,
	guild_id:         string,
	content:          string,
	author_id:        string,
	author_name:      string,
	timestamp:        string,
	edited_timestamp: string,
	webhook_id:       string,
	type:             int,
	flags:            u64,
	allocator:        runtime.Allocator,
}

// Channel is a decoded Discord channel object owned by allocator; release it
// with channel_destroy.
Channel :: struct {
	id:              string,
	name:            string,
	guild_id:        string,
	topic:           string,
	owner_id:        string,
	last_message_id: string,
	type:            int,
	position:        int,
	nsfw:            bool,
	allocator:       runtime.Allocator,
}

// Slash_Command is a global application command descriptor or response.
// Request-only options_json is copied verbatim as a JSON array.
Slash_Command :: struct {
	id:              string,
	application_id:  string,
	version:         string,
	name:            string,
	description:     string,
	options_json:    string,
	type:            int,
	allocator:       runtime.Allocator,
}

// Api_Error_Info is the parsed Discord REST error envelope and rate-limit
// snapshot. Release owned strings with api_error_destroy.
Api_Error_Info :: struct {
	status:     u16,
	code:       int,
	message:    string,
	rate_limit: Rate_Limit,
	allocator:  runtime.Allocator,
}

// Gateway_Opcode is a Discord Gateway v10 opcode.
Gateway_Opcode :: enum u8 {
	Dispatch             = 0,
	Heartbeat            = 1,
	Identify             = 2,
	Presence_Update      = 3,
	Voice_State_Update   = 4,
	Resume               = 6,
	Reconnect            = 7,
	Request_Guild_Members = 8,
	Invalid_Session      = 9,
	Hello                = 10,
	Heartbeat_Ack        = 11,
}

// Gateway_Frame is one decoded Gateway payload. event, data and allocator
// describe owned storage released by gateway_frame_destroy.
Gateway_Frame :: struct {
	opcode:                   Gateway_Opcode,
	sequence:                 i64,
	has_sequence:             bool,
	event:                    string,
	data:                     []u8,
	heartbeat_interval_ms:    i64,
	invalid_session_resumable: bool,
	allocator:                runtime.Allocator,
}

// Gateway_Client is a thin onaz:net/ws driver around one Gateway connection.
// Last event sequence is tracked for gateway_send_heartbeat and resume use.
Gateway_Client :: struct {
	conn:         ws.Conn,
	allocator:    runtime.Allocator,
	sequence:     i64,
	has_sequence: bool,
	connected:    bool,
}

@(private)
free_string :: proc(text: string, allocator: runtime.Allocator) {
	if len(text) > 0 {
		runtime.delete(text, allocator)
	}
}

@(private)
zero_string :: proc(text: ^string, allocator: runtime.Allocator) {
	free_string(text^, allocator)
	text^ = ""
}

// rate_limit_destroy frees the owned bucket string and resets the value.
rate_limit_destroy :: proc(r: ^Rate_Limit) {
	if r == nil {
		return
	}
	allocator := r.allocator
	free_string(r.bucket, allocator)
	r^ = Rate_Limit{allocator = allocator}
}

// embed_destroy clears a borrowed embed descriptor without freeing its views.
embed_destroy :: proc(e: ^Embed) {
	if e == nil {
		return
	}
	e^ = {}
}

// embed_field_destroy clears a borrowed embed field descriptor.
embed_field_destroy :: proc(f: ^Embed_Field) {
	if f == nil {
		return
	}
	f^ = {}
}

// message_params_destroy clears a borrowed message parameter descriptor.
message_params_destroy :: proc(p: ^Message_Params) {
	if p == nil {
		return
	}
	p^ = {}
}

// file_attachment_destroy clears a borrowed file attachment descriptor.
file_attachment_destroy :: proc(f: ^File_Attachment) {
	if f == nil {
		return
	}
	f^ = {}
}

// message_destroy frees every owned string and resets the message.
message_destroy :: proc(m: ^Message) {
	if m == nil {
		return
	}
	allocator := m.allocator
	zero_string(&m.id, allocator)
	zero_string(&m.channel_id, allocator)
	zero_string(&m.guild_id, allocator)
	zero_string(&m.content, allocator)
	zero_string(&m.author_id, allocator)
	zero_string(&m.author_name, allocator)
	zero_string(&m.timestamp, allocator)
	zero_string(&m.edited_timestamp, allocator)
	zero_string(&m.webhook_id, allocator)
	m^ = Message{allocator = allocator}
}

// channel_destroy frees every owned string and resets the channel.
channel_destroy :: proc(ch: ^Channel) {
	if ch == nil {
		return
	}
	allocator := ch.allocator
	zero_string(&ch.id, allocator)
	zero_string(&ch.name, allocator)
	zero_string(&ch.guild_id, allocator)
	zero_string(&ch.topic, allocator)
	zero_string(&ch.owner_id, allocator)
	zero_string(&ch.last_message_id, allocator)
	ch^ = Channel{allocator = allocator}
}

// slash_command_destroy frees response-owned strings and resets the command.
slash_command_destroy :: proc(cmd: ^Slash_Command) {
	if cmd == nil {
		return
	}
	allocator := cmd.allocator
	zero_string(&cmd.id, allocator)
	zero_string(&cmd.application_id, allocator)
	zero_string(&cmd.version, allocator)
	zero_string(&cmd.name, allocator)
	zero_string(&cmd.description, allocator)
	cmd^ = Slash_Command{allocator = allocator}
}

// api_error_destroy frees the error message and nested rate-limit bucket.
api_error_destroy :: proc(info: ^Api_Error_Info) {
	if info == nil {
		return
	}
	allocator := info.allocator
	zero_string(&info.message, allocator)
	rate_limit_destroy(&info.rate_limit)
	info^ = Api_Error_Info{allocator = allocator}
}

// gateway_frame_destroy frees the event name and raw data payload.
gateway_frame_destroy :: proc(f: ^Gateway_Frame) {
	if f == nil {
		return
	}
	allocator := f.allocator
	zero_string(&f.event, allocator)
	if len(f.data) > 0 {
		runtime.delete(f.data, allocator)
	}
	f^ = Gateway_Frame{allocator = allocator}
}
