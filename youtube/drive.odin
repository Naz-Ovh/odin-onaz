package youtube

import "base:runtime"
import json "core:encoding/json"

// Google Drive videos: the playback answer wraps a YouTube player
// response; signed URLs, no solver. Port of drive.rs.

// drive_video returns the menu of a Drive video, or false.
drive_video :: proc(body: string, user_agent: string, options: Menu_Options, allocator: runtime.Allocator) -> (Yt_Video, bool) {
	root, err := json.parse_string(body, .JSON, true, context.temp_allocator)
	if err != .None {
		return {}, false
	}
	defer json.destroy_value(root, context.temp_allocator)
	inner, has_inner := jtext(jget(jget(root, "mediaStreamingData"), "serializedHouseBrandPlayerResponse"))
	if !has_inner {
		return {}, false
	}
	player, ok := parse_player_response(inner, allocator)
	if !ok {
		return {}, false
	}
	streams := make([dynamic]Yt_Stream, 0, allocator)
	for format in player.formats {
		if stream, sok := drive_stream(format, user_agent, allocator); sok {
			append(&streams, stream)
		}
	}
	choices := build_menu(streams[:], options, allocator)
	if len(choices) == 0 {
		return {}, false
	}
	video: Yt_Video
	video.video_id = player.video_id
	video.length_seconds = player.length_seconds
	video.choices = choices
	return video, true
}

drive_stream :: proc(format: Raw_Format, user_agent: string, allocator: runtime.Allocator) -> (Yt_Stream, bool) {
	row, found := itag_lookup(format.itag)
	if !found || len(format.url) == 0 {
		return {}, false
	}
	if !format_signed(format) || urlq_has(format.url, "n") {
		return {}, false
	}
	fps := format.fps
	if fps == 0 && !itag_is_audio(row) {
		fps = u32(row.fps_or_alias)
	}
	stream: Yt_Stream
	stream.itag = format.itag
	stream.url = format.url
	stream.size = format.content_length
	stream.mime = format.mime
	stream.init_range = format.init_range
	stream.index_range = format.index_range
	stream.duration_ms = format.approx_duration_ms
	stream.fps = fps
	stream.width = format.width
	stream.height = format.height
	stream.bitrate = format.bitrate
	stream.user_agent = clone_str(user_agent, allocator)
	stream.client = "drive"
	return stream, true
}