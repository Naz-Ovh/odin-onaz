package detect

import "core:slice"
import "core:strings"

// Inline-DASH stream read shared by the Facebook and Instagram
// menus: best video stream per frame size plus the manifest's
// default audio, from crates/fdm-detect/src/facebook/menu.rs and
// instagram/menu.rs (identical in Rust).

Site_Video_Stream :: struct {
	width:     u32,
	height:    u32,
	bandwidth: u64,
	codec:     string,
	url:       string,
}

site_video_stream_destroy :: proc(s: Site_Video_Stream, allocator := context.allocator) {
	free_string(s.codec, allocator)
	free_string(s.url, allocator)
}

Site_Audio_Stream :: struct {
	bandwidth: u64,
	url:       string,
}

site_audio_stream_destroy :: proc(s: Site_Audio_Stream, allocator := context.allocator) {
	free_string(s.url, allocator)
}

Site_Dash_Streams :: struct {
	video:      [dynamic]Site_Video_Stream,
	audio:      Site_Audio_Stream,
	has_audio:  bool,
	aspect_w:   u32,
	aspect_h:   u32,
	has_aspect: bool,
	duration:   f64,
}

site_dash_streams_destroy :: proc(streams: ^Site_Dash_Streams, allocator := context.allocator) {
	for s in streams.video {
		site_video_stream_destroy(s, allocator)
	}
	delete(streams.video)
	if streams.has_audio {
		site_audio_stream_destroy(streams.audio, allocator)
	}
}

site_stream_area_less :: proc(a, b: Site_Video_Stream) -> bool {
	area_a := u64(a.width) * u64(a.height)
	area_b := u64(b.width) * u64(b.height)
	if area_a != area_b {
		return area_a > area_b
	}
	return a.bandwidth > b.bandwidth
}

site_rep_is_mp4 :: proc(rep: Representation) -> bool {
	if !rep.has_mime {
		return true
	}
	return strings.has_suffix(lower_owned(rep.mime_type, context.temp_allocator), "/mp4")
}

site_rep_file_url :: proc(rep: Representation) -> (url: string, ok: bool) {
	switch a in rep.addressing {
	case File_Addressing:
		return a.url, true
	case Indexed_Addressing:
		return a.url, true
	case Segments_Addressing:
		return "", false
	case nil:
		return "", false
	}
	return "", false
}

site_read_dash_streams :: proc(manifest: string, base_url: string, allocator := context.allocator) -> Site_Dash_Streams {
	streams: Site_Dash_Streams
	streams.video = make([dynamic]Site_Video_Stream, allocator)
	if len(manifest) == 0 {
		return streams
	}
	mpd, err := parse_mpd(base_url, manifest, allocator)
	if err != nil {
		return streams
	}
	defer mpd_destroy(mpd, allocator)
	for period in mpd.periods {
		for set in period.sets {
			for rep in set.representations {
				if rep.kind != .Video || rep.protected || !site_rep_is_mp4(rep) {
					continue
				}
				if rep.width == nil || rep.height == nil || rep.width.? == 0 || rep.height.? == 0 {
					continue
				}
				file_url, fok := site_rep_file_url(rep)
				if !fok {
					continue
				}
				stream: Site_Video_Stream
				stream.width = rep.width.?
				stream.height = rep.height.?
				stream.bandwidth = rep.bandwidth
				stream.codec = clone_string(site_codec_name(rep.codecs), allocator)
				stream.url = clone_string(file_url, allocator)
				found := -1
				for i in 0 ..< len(streams.video) {
					if streams.video[i].width == stream.width && streams.video[i].height == stream.height {
						found = i
						break
					}
				}
				if found >= 0 {
					if streams.video[found].bandwidth < stream.bandwidth {
						site_video_stream_destroy(streams.video[found], allocator)
						streams.video[found] = stream
					} else {
						site_video_stream_destroy(stream, allocator)
					}
				} else {
					append(&streams.video, stream)
				}
			}
		}
	}
	slice.stable_sort_by(streams.video[:], site_stream_area_less)
	if len(streams.video) > 0 {
		streams.aspect_w = streams.video[0].width
		streams.aspect_h = streams.video[0].height
		streams.has_aspect = true
	}
	streams.duration = mpd_total_duration(mpd)
	if da := mpd_default_audio(mpd); da != nil && !da.protected && site_rep_is_mp4(da^) {
		if audio_url, aok := site_rep_file_url(da^); aok {
			streams.audio.bandwidth = da.bandwidth
			streams.audio.url = clone_string(audio_url, allocator)
			streams.has_audio = true
		}
	}
	return streams
}

