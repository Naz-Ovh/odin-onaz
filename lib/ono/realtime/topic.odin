package realtime

import "core:mem"
import njson "onaz:encoding/njson"
import "onaz:ono"

// TOPIC_DEFAULT_HISTORY_BYTES is the history byte limit of one topic when the setting leaves it at zero.
@(private)
TOPIC_DEFAULT_HISTORY_BYTES :: 64 * 1024

// TOPIC_DEFAULT_MAX_TOPICS is how many topics one pattern keeps alive when the setting leaves it at zero.
@(private)
TOPIC_DEFAULT_MAX_TOPICS :: 10_000

// TOPIC_MAX_KEY_BYTES bounds the key of one Newest publish.
@(private)
TOPIC_MAX_KEY_BYTES :: 1024

// Slow tells what happens to a member of a ruled topic whose output waits.
Slow :: enum u8 {
	Close,
	Drop,
	Newest,
}

// Topic configures one topic pattern. The zero value of a field takes the safe default in the table of the README.
Topic :: struct {
	history:         int,
	history_bytes:   int,
	history_seconds: int,
	slow:            Slow,
	max_topics:      int,
	max_members:     int,
	keep_seconds:    int,
	presence:        bool,
	presence_ms:     int,
	max_me_bytes:    int,
	presence_max:    int,
}

// Join_Result is the outcome of realtime.join.
Join_Result :: enum u8 {
	Joined,
	Joined_Gap,
	Full,
	Invalid,
	Closed,
	Unavailable,
}

// Topic_Envelope is the wire form of one ruled topic message.
@(private)
Topic_Envelope :: struct($T: typeid) {
	event: string,
	topic: string,
	seq:   u64,
	data:  T,
}

// Topic_Encode_Ctx carries the values of one ruled publish to its encoder.
@(private)
Topic_Encode_Ctx :: struct {
	event: string,
	topic: string,
	value: rawptr,
}

// topic converts a Topic to the rule of ono.
@(private)
topic_rule :: #force_inline proc(cfg: Topic) -> ono.Ws_Topic_Rule {
	return ono.Ws_Topic_Rule{
		history         = cfg.history,
		history_bytes   = cfg.history_bytes,
		history_seconds = cfg.history_seconds,
		slow            = ono.Ws_Topic_Slow(cfg.slow),
		max_topics      = cfg.max_topics,
		max_members     = cfg.max_members,
		keep_seconds    = cfg.keep_seconds,
		presence        = cfg.presence,
		presence_ms     = cfg.presence_ms,
		max_me_bytes    = cfg.max_me_bytes,
		presence_max    = cfg.presence_max,
	}
}

// topic registers one topic pattern on app. pattern is an exact topic name or a prefix ending in /*.
topic :: proc(app: ^ono.App($S), pattern: string, cfg: Topic) {
	if app == nil {
		return
	}
	problem := ono.ws_topic_register(app, pattern, topic_rule(cfg))
	if len(problem) > 0 {
		ono.app_error_note(app, "realtime topic", pattern, problem)
	}
}

// join adds ws to topic on its loop. since is the last sequence the client kept, or nil for live only.
join :: proc(ws: ^ono.Ws($S), name: string, since: Maybe(u64) = nil) -> Join_Result {
	result := ono.ws_topic_join(ws, name, since)
	switch result {
	case .Joined:
		return .Joined
	case .Joined_Gap:
		return .Joined_Gap
	case .Full:
		return .Full
	case .Invalid:
		return .Invalid
	case .Closed:
		return .Closed
	case .Unavailable:
		return .Unavailable
	}
	return .Unavailable
}

// leave removes ws from topic on its loop and tells whether it was a member.
leave :: proc(ws: ^ono.Ws($S), name: string) -> bool {
	return ono.ws_topic_leave(ws, name)
}

// publish sends one event with data to every subscriber of topic on all loops. The envelope is encoded
// once. On a ruled topic the message also carries its sequence, and key picks the newest slot of
// a slow member under the Newest rule. Without a pattern it behaves like the plain publish of ono.
publish :: proc(app: ^ono.App($S), name, event: string, value: $T, key := "") -> bool {
	if app == nil || len(name) == 0 || len(event) == 0 || len(key) > TOPIC_MAX_KEY_BYTES {
		return false
	}
	v := value
	ctx := Topic_Encode_Ctx{event = event, topic = name, value = rawptr(&v)}
	encode := proc(data: rawptr, seq: u64, alloc: mem.Allocator) -> ([]u8, bool) {
		c := cast(^Topic_Encode_Ctx)data
		if c == nil {
			return nil, false
		}
		vp := cast(^T)c.value
		env := Topic_Envelope(T){event = c.event, topic = c.topic, seq = seq, data = vp^}
		bytes, err := njson.marshal(env, njson.MARSHAL_DEFAULT, alloc)
		return bytes, err == .None
	}
	result := ono.ws_topic_publish(app, name, key, encode, rawptr(&ctx))
	switch result {
	case .Not_Ruled:
		env := Event_Data(T){event = event, data = value}
		return ono.ws_publish_json(app, name, env)
	case .Ruled_Ok:
		return true
	case .Ruled_Failed:
		return false
	}
	return false
}
