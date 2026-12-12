package youtube

import "base:runtime"
import json "core:encoding/json"

// Reading a player response (ytInitialPlayerResponse or an InnerTube
// answer). Port of crates/fdm-youtube/src/response.rs, via
// core:encoding/json values.

// Raw_Format is one entry of streamingData.formats/adaptiveFormats.
Raw_Format :: struct {
	itag:               u32,
	url:                string,
	s:                  string,
	sp:                 string,
	fps:                u32,
	width:              u32,
	height:             u32,
	bitrate:            u32,
	content_length:     Maybe(u64),
	init_range:         Maybe(Obj_Range),
	index_range:        Maybe(Obj_Range),
	approx_duration_ms: Maybe(u64),
	is_drc:             bool,
	mime:               string,
	audio_default:      Maybe(bool),
}

// format_signed reports whether the URL already carries a signature.
format_signed :: proc(f: Raw_Format) -> bool {
	if len(f.url) == 0 {
		return false
	}
	sp := f.sp
	if len(sp) == 0 {
		sp = "signature"
	}
	return urlq_has(f.url, sp) || urlq_has(f.url, "sig") || urlq_has(f.url, "signature")
}

// Raw_Caption is one caption track before offering.
Raw_Caption :: struct {
	base_url: string,
	language: string,
	kind:     string,
}

// Player_Response is what parse_player_response reads.
Player_Response :: struct {
	video_id:         string,
	title:            string,
	length_seconds:   Maybe(u64),
	is_live:          bool,
	status:           string,
	reason:           string,
	formats:          []Raw_Format,
	captions:         []Raw_Caption,
	hls_manifest_url: string,
	logged_out:       Maybe(bool),
	datasync_id:      string,
	visitor_data:     string,
	player_url:       string,
}

jget :: proc(value: json.Value, key: string) -> json.Value {
	obj, is_obj := value.(json.Object)
	if !is_obj {
		return nil
	}
	found, has := obj[key]
	if !has {
		return nil
	}
	return found
}

jtext :: proc(value: json.Value) -> (string, bool) {
	s, is_str := value.(json.String)
	if !is_str || len(s) == 0 {
		return "", false
	}
	return string(s), true
}

jnum :: proc(value: json.Value) -> (u64, bool) {
	#partial switch v in value {
	case json.Integer:
		if v < 0 {
			return 0, false
		}
		return u64(v), true
	case json.Float:
		if v < 0 {
			return 0, false
		}
		u := u64(v)
		if f64(u) != v {
			return 0, false
		}
		return u, true
	case json.String:
		return parse_u64_str(string(v))
	case:
		return 0, false
	}
}

jbool :: proc(value: json.Value) -> (bool, bool) {
	b, is_bool := value.(json.Boolean)
	return bool(b), is_bool
}

jrange :: proc(value: json.Value) -> Maybe(Obj_Range) {
	start, start_ok := jnum(jget(value, "start"))
	end, end_ok := jnum(jget(value, "end"))
	if !start_ok || !end_ok {
		return nil
	}
	return Obj_Range{start = start, end = end}
}

jnum_maybe :: proc(value: json.Value) -> Maybe(u64) {
	n, ok := jnum(value)
	if !ok {
		return nil
	}
	return n
}

jnum_u32 :: proc(value: json.Value) -> u32 {
	n, ok := jnum(value)
	if !ok || n > u64(max(u32)) {
		return 0
	}
	return u32(n)
}

clone_or_empty :: proc(value: json.Value, allocator: runtime.Allocator) -> string {
	s, ok := jtext(value)
	if !ok {
		return ""
	}
	return clone_str(s, allocator)
}

parse_format :: proc(value: json.Value, allocator: runtime.Allocator) -> (Raw_Format, bool) {
	itag64, ok := jnum(jget(value, "itag"))
	if !ok || itag64 > u64(max(u32)) {
		return {}, false
	}
	itag := u32(itag64)
	is_drc, _ := jbool(jget(value, "isDrc"))
	if is_drc {
		if row, found := itag_lookup(itag); found && itag_is_audio(row) && row.fps_or_alias != 0 {
			itag = u32(row.fps_or_alias)
		}
	}
	out: Raw_Format
	out.itag = itag
	out.url = clone_or_empty(jget(value, "url"), allocator)
	out.sp = "signature"
	out.fps = jnum_u32(jget(value, "fps"))
	out.width = jnum_u32(jget(value, "width"))
	out.height = jnum_u32(jget(value, "height"))
	out.bitrate = jnum_u32(jget(value, "bitrate"))
	out.content_length = jnum_maybe(jget(value, "contentLength"))
	out.init_range = jrange(jget(value, "initRange"))
	out.index_range = jrange(jget(value, "indexRange"))
	out.approx_duration_ms = jnum_maybe(jget(value, "approxDurationMs"))
	out.is_drc = is_drc
	out.mime = clone_or_empty(jget(value, "mimeType"), allocator)
	if audio_default, present := jbool(jget(jget(value, "audioTrack"), "audioIsDefault")); present {
		out.audio_default = audio_default
	}
	cipher, has_cipher := jtext(jget(value, "signatureCipher"))
	if !has_cipher {
		cipher, has_cipher = jtext(jget(value, "cipher"))
	}
	if has_cipher {
		for pair in urlq_pairs(cipher, context.temp_allocator) {
			switch pair[0] {
			case "url":
				if len(out.url) > 0 {
					delete(out.url, allocator)
				}
				out.url = clone_str(pair[1], allocator)
			case "s":
				out.s = clone_str(pair[1], allocator)
			case "sp":
				if len(pair[1]) > 0 {
					out.sp = clone_str(pair[1], allocator)
				}
			case "sig":
				if len(out.url) > 0 {
					new_url := urlq_set(out.url, "sig", pair[1], allocator)
					delete(out.url, allocator)
					out.url = new_url
				}
			case:
			}
		}
	}
	return out, true
}

fill_response :: proc(root: json.Value, out: ^Player_Response, allocator: runtime.Allocator) {
	details := jget(root, "videoDetails")
	status := jget(root, "playabilityStatus")
	resp_ctx := jget(root, "responseContext")
	main := jget(resp_ctx, "mainAppWebResponseContext")
	out.video_id = clone_or_empty(jget(details, "videoId"), allocator)
	out.title = clone_or_empty(jget(details, "title"), allocator)
	out.length_seconds = jnum_maybe(jget(details, "lengthSeconds"))
	is_live, _ := jbool(jget(details, "isLive"))
	out.is_live = is_live
	out.status = clone_or_empty(jget(status, "status"), allocator)
	out.reason = clone_or_empty(jget(status, "reason"), allocator)
	out.hls_manifest_url = clone_or_empty(jget(jget(root, "streamingData"), "hlsManifestUrl"), allocator)
	if logged_out, present := jbool(jget(main, "loggedOut")); present {
		out.logged_out = logged_out
	}
	out.datasync_id = clone_or_empty(jget(main, "datasyncId"), allocator)
	out.visitor_data = clone_or_empty(jget(resp_ctx, "visitorData"), allocator)
	out.player_url = clone_or_empty(jget(jget(root, "assets"), "js"), allocator)
	if len(out.player_url) == 0 {
		out.player_url = clone_or_empty(jget(root, "jsUrl"), allocator)
	}
	formats := make([dynamic]Raw_Format, 0, allocator)
	streaming := jget(root, "streamingData")
	list_names := [2]string{"formats", "adaptiveFormats"}
	for list_index in 0 ..< 2 {
		list_name := list_names[list_index]
		arr, is_arr := jget(streaming, list_name).(json.Array)
		if !is_arr {
			continue
		}
		for entry in arr {
			if format, ok := parse_format(entry, allocator); ok {
				append(&formats, format)
			}
		}
	}
	out.formats = formats[:]
	captions := make([dynamic]Raw_Caption, 0, allocator)
	tracks_root := jget(jget(jget(root, "captions"), "playerCaptionsTracklistRenderer"), "captionTracks")
	if arr, is_arr := tracks_root.(json.Array); is_arr {
		for entry in arr {
			base_url, has_url := jtext(jget(entry, "baseUrl"))
			if !has_url {
				continue
			}
			caption: Raw_Caption
			caption.base_url = clone_str(base_url, allocator)
			caption.language = clone_or_empty(jget(entry, "languageCode"), allocator)
			caption.kind = clone_or_empty(jget(entry, "kind"), allocator)
			append(&captions, caption)
		}
	}
	out.captions = captions[:]
}

// parse_player_response parses a player response JSON document. Returns
// false when it is not a JSON object (wrapped forms are unwrapped).
parse_player_response :: proc(text: string, allocator: runtime.Allocator) -> (Player_Response, bool) {
	root, err := json.parse_string(text, .JSON, true, context.temp_allocator)
	if err != .None {
		return {}, false
	}
	defer json.destroy_value(root, context.temp_allocator)
	if _, is_obj := root.(json.Object); !is_obj {
		return {}, false
	}
	return parse_response_value(root, allocator)
}

parse_response_value :: proc(root: json.Value, allocator: runtime.Allocator) -> (Player_Response, bool) {
	wrap_keys := [2]string{"playerResponse", "player_response"}
	for key_index in 0 ..< 2 {
		key := wrap_keys[key_index]
		wrapped := jget(root, key)
		if wrapped == nil {
			continue
		}
		if _, is_obj := wrapped.(json.Object); is_obj {
			return parse_response_value(wrapped, allocator)
		}
		if s, is_str := wrapped.(json.String); is_str {
			return parse_player_response(string(s), allocator)
		}
	}
	out: Player_Response
	fill_response(root, &out, allocator)
	return out, true
}