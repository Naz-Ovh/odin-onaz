// The Matroska output planned from two indexed WebM files: the head
// (EBML header to Cues) and where every span of clusters goes. Subtitle
// languages add S_TEXT/UTF8 tracks whose small clusters are placed
// among the copied spans by time.

package mux

// MKVPLAN_VIDEO_TRACK and MKVPLAN_AUDIO_TRACK are the output track
// numbers (1 and 2).
MKVPLAN_VIDEO_TRACK :: 1
MKVPLAN_AUDIO_TRACK :: 2

// MKVPLAN_SCALE is the writer's timestamp scale (1 ms); clusters are
// copied as they are, so the inputs must use it too.
MKVPLAN_SCALE :: 1_000_000

// Mkvplan_Insert is a subtitle cluster made by the plan, written at
// its offset together with the head. bytes is owned.
Mkvplan_Insert :: struct {
	at:    u64,
	bytes: [dynamic]byte,
}

// Mkvplan_Cue_Point is one Cues entry: (time ms, cluster position from
// the Segment's data).
Mkvplan_Cue_Point :: struct {
	time:    u64,
	cluster: u64,
}

// Mkvplan_Layout is the planned output file. head, places, seconds,
// inserts and their bytes are owned. places[0] is video, places[1] is
// audio, in source order.
Mkvplan_Layout :: struct {
	head:    [dynamic]byte,
	size:    u64,
	places:  [2][dynamic]Fmp4_Place,
	seconds: [2][dynamic]f64,
	inserts: [dynamic]Mkvplan_Insert,
}

free_mkvplan_layout :: proc(layout: ^Mkvplan_Layout) {
	destroy_dynamic(&layout.head)
	destroy_dynamic(&layout.places[0])
	destroy_dynamic(&layout.places[1])
	destroy_dynamic(&layout.seconds[0])
	destroy_dynamic(&layout.seconds[1])
	for insert_index in 0 ..< len(layout.inserts) {
		insert_entry := &layout.inserts[insert_index]
		destroy_dynamic(&insert_entry.bytes)
	}
	destroy_dynamic(&layout.inserts)
}

// Mkvplan_Placement is where everything after the head goes (see
// mkvplan_placement).
Mkvplan_Placement :: struct {
	places:  [2][dynamic]Fmp4_Place,
	points:  [dynamic]Mkvplan_Cue_Point,
	inserts: [dynamic]Mkvplan_Insert,
	end:     u64,
}

free_mkvplan_placement :: proc(placement: ^Mkvplan_Placement) {
	destroy_dynamic(&placement.places[0])
	destroy_dynamic(&placement.places[1])
	destroy_dynamic(&placement.points)
	for insert_index in 0 ..< len(placement.inserts) {
		insert_entry := &placement.inserts[insert_index]
		destroy_dynamic(&insert_entry.bytes)
	}
	destroy_dynamic(&placement.inserts)
}

// mkvplan_f64_max is f64::max: a NaN operand gives the other one.
mkvplan_f64_max :: proc(a: f64, b: f64) -> f64 {
	if a != a {
		return b
	}
	if b != b {
		return a
	}
	if a > b {
		return a
	}
	return b
}

// mkvplan_ms_f64 converts ms to f64 (exact below 2^53 ms).
mkvplan_ms_f64 :: proc(ms_value: u64) -> f64 {
	return f64(ms_value)
}

// mkvplan_ms_u64 converts a non-negative ms duration back to whole ms,
// saturating as Rust's float-to-int cast does (NaN gives 0).
mkvplan_ms_u64 :: proc(ms_value: f64) -> u64 {
	if !(ms_value > 0) {
		return 0
	}
	if ms_value >= 18446744073709551616.0 {
		return max(u64)
	}
	return u64(ms_value)
}

// mkvplan_end_ms is a file's end in ms: its Info duration when present,
// else its last span's time, at least that time.
mkvplan_end_ms :: proc(indexed: ^Mkvplan_Indexed) -> f64 {
	last_ms: f64 = 0
	if len(indexed.spans) > 0 {
		last_ms = mkvplan_ms_f64(indexed.spans[len(indexed.spans) - 1].time)
	}
	end_value := last_ms
	if indexed.duration != nil {
		end_value = mkvplan_f64_max(indexed.duration.(f64), last_ms)
	}
	return end_value
}

// mkvplan_span_seconds is each span's length in seconds, to the file's
// duration for the last one.
mkvplan_span_seconds :: proc(indexed: ^Mkvplan_Indexed, duration_ms: f64, allocator := context.allocator) -> (seconds_list: [dynamic]f64, err: Error) {
	out_values, aerr := make([dynamic]f64, 0, len(indexed.spans), allocator)
	if aerr != nil {
		return {}, aerr
	}
	for span_index in 0 ..< len(indexed.spans) {
		next_ms := duration_ms
		if span_index + 1 < len(indexed.spans) {
			next_ms = mkvplan_ms_f64(indexed.spans[span_index + 1].time)
		}
		diff_value := next_ms - mkvplan_ms_f64(indexed.spans[span_index].time)
		if !(diff_value > 0) {
			diff_value = 0
		}
		if aerr2 := safe_append(&out_values, diff_value / 1000.0); aerr2 != nil {
			delete(out_values)
			return {}, aerr2
		}
	}
	return out_values, nil
}

// mkvplan_slot_index is the index of the last video span starting at
// or before time_ms (0 when none does).
mkvplan_slot_index :: proc(video: ^Mkvplan_Indexed, time_ms: u64) -> int {
	lo := 0
	hi := len(video.spans)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if video.spans[mid].time <= time_ms {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo == 0 {
		return 0
	}
	return lo - 1
}

mkvplan_append_place :: proc(placement: ^Mkvplan_Placement, track_index: int, src: u64, length: u64, pos: ^u64, order: ^u32) -> Error {
	place_entry := Fmp4_Place{src = src, len = length, dst = pos^, order = order^}
	if aerr := safe_append(&placement.places[track_index], place_entry); aerr != nil {
		return aerr
	}
	order^ += 1
	next_pos, add_ok := checked_add_u64(pos^, length)
	if !add_ok {
		return Mux_Error.Overflow
	}
	pos^ = next_pos
	return nil
}

// mkvplan_placement places every video span from start on, each
// followed by the audio spans and text clusters that start with it,
// by time. It takes ownership of text_clusters.
mkvplan_placement :: proc(video: ^Mkvplan_Indexed, audio: ^Mkvplan_Indexed, text_clusters: [dynamic]Subs_Text_Cluster, start: u64, segment: u64, allocator := context.allocator) -> (placement: Mkvplan_Placement, err: Error) {
	built: Mkvplan_Placement
	owned_clusters := text_clusters
	defer {
		if err != nil {
			free_mkvplan_placement(&built)
			for cluster_index in 0 ..< len(owned_clusters) {
				cluster_entry := &owned_clusters[cluster_index]
				destroy_dynamic(&cluster_entry.bytes)
			}
			destroy_dynamic(&owned_clusters)
		}
	}
	video_places, verr := make([dynamic]Fmp4_Place, 0, len(video.spans), allocator)
	if verr != nil {
		err = verr
		return {}, err
	}
	built.places[0] = video_places
	audio_places, aerr := make([dynamic]Fmp4_Place, 0, len(audio.spans), allocator)
	if aerr != nil {
		err = aerr
		return {}, err
	}
	built.places[1] = audio_places
	points_value, perr := make([dynamic]Mkvplan_Cue_Point, 0, len(video.spans), allocator)
	if perr != nil {
		err = perr
		return {}, err
	}
	built.points = points_value
	inserts_value, ierr := make([dynamic]Mkvplan_Insert, 0, len(owned_clusters), allocator)
	if ierr != nil {
		err = ierr
		return {}, err
	}
	built.inserts = inserts_value
	audio_slots, serr := make([dynamic]int, 0, len(audio.spans), allocator)
	if serr != nil {
		err = serr
		return {}, err
	}
	defer destroy_dynamic(&audio_slots)
	for audio_span in audio.spans {
		if aerr2 := safe_append(&audio_slots, mkvplan_slot_index(video, audio_span.time)); aerr2 != nil {
			err = aerr2
			return {}, err
		}
	}
	text_slots, terr := make([dynamic]int, 0, len(owned_clusters), allocator)
	if terr != nil {
		err = terr
		return {}, err
	}
	defer destroy_dynamic(&text_slots)
	for text_cluster in owned_clusters {
		if aerr2 := safe_append(&text_slots, mkvplan_slot_index(video, text_cluster.time)); aerr2 != nil {
			err = aerr2
			return {}, err
		}
	}
	pos := start
	order_value: u32 = 0
	audio_index := 0
	text_index := 0
	for video_index in 0 ..< len(video.spans) {
		video_span := &video.spans[video_index]
		if pos < segment {
			err = Mux_Error.Overflow
			return {}, err
		}
		point_value := Mkvplan_Cue_Point{time = video_span.time, cluster = pos - segment}
		if aerr2 := safe_append(&built.points, point_value); aerr2 != nil {
			err = aerr2
			return {}, err
		}
		if perr2 := mkvplan_append_place(&built, 0, video_span.offset, video_span.len, &pos, &order_value); perr2 != nil {
			err = perr2
			return {}, err
		}
		for {
			has_audio_next := audio_index < len(audio_slots) && audio_slots[audio_index] == video_index
			has_text_next := text_index < len(text_slots) && text_slots[text_index] == video_index
			if !has_audio_next && !has_text_next {
				break
			}
			text_first := false
			if has_text_next && has_audio_next {
				text_first = owned_clusters[text_index].time < audio.spans[audio_index].time
			} else if has_text_next {
				text_first = true
			}
			if text_first {
				cluster_entry := &owned_clusters[text_index]
				insert_len := u64(len(cluster_entry.bytes))
				insert_value := Mkvplan_Insert{at = pos, bytes = cluster_entry.bytes}
				cluster_entry.bytes = {}
				if aerr2 := safe_append(&built.inserts, insert_value); aerr2 != nil {
					destroy_dynamic(&insert_value.bytes)
					err = aerr2
					return {}, err
				}
				next_pos, add_ok := checked_add_u64(pos, insert_len)
				if !add_ok {
					err = Mux_Error.Overflow
					return {}, err
				}
				pos = next_pos
				text_index += 1
			} else {
				audio_span := &audio.spans[audio_index]
				if perr2 := mkvplan_append_place(&built, 1, audio_span.offset, audio_span.len, &pos, &order_value); perr2 != nil {
					err = perr2
					return {}, err
				}
				audio_index += 1
			}
		}
	}
	built.end = pos
	for cluster_index in 0 ..< len(owned_clusters) {
		cluster_entry := &owned_clusters[cluster_index]
		destroy_dynamic(&cluster_entry.bytes)
	}
	destroy_dynamic(&owned_clusters)
	return built, nil
}
// mkvplan_plan_pair plans the output for a video and an audio WebM file.
mkvplan_plan_pair :: proc(video: ^Mkvplan_Indexed, audio: ^Mkvplan_Indexed, allocator := context.allocator) -> (layout: Mkvplan_Layout, err: Error) {
	return mkvplan_plan_pair_with(video, audio, nil, allocator)
}

// mkvplan_plan_pair_with plans the output with subtitle languages:
// S_TEXT/UTF8 tracks 3, 4, ... whose blocks go in small clusters of
// their own, each placed among the copied spans by its time. Cue times
// count from the video's first cluster and are cut at its end. An
// input's timestamp scale not 1 ms, a track number past one byte, or a
// subtitle track that cannot be built is an error.
mkvplan_plan_pair_with :: proc(video: ^Mkvplan_Indexed, audio: ^Mkvplan_Indexed, subtitles: []Subtitle_Track, allocator := context.allocator) -> (layout: Mkvplan_Layout, err: Error) {
	if video.scale != MKVPLAN_SCALE || audio.scale != MKVPLAN_SCALE {
		return {}, Mux_Error.Unsupported
	}
	if video.number > 126 || audio.number > 126 {
		return {}, Mux_Error.Does_Not_Fit
	}
	video_end_ms := mkvplan_end_ms(video)
	duration_ms := mkvplan_f64_max(video_end_ms, mkvplan_end_ms(audio))
	base_ms: u64 = 0
	if len(video.spans) > 0 {
		base_ms = video.spans[0].time
	}
	limit_ms := saturating_sub_u64(mkvplan_ms_u64(video_end_ms), base_ms)
	tracks_value, terr := make([dynamic]Mkv_Track, 0, 2 + len(subtitles), allocator)
	if terr != nil {
		return {}, terr
	}
	video_clone, vclone_err := mkvplan_clone_track(&video.track, allocator)
	if vclone_err != nil {
		destroy_dynamic(&tracks_value)
		return {}, vclone_err
	}
	video_clone.lacing = true
	if aerr := safe_append(&tracks_value, video_clone); aerr != nil {
		free_mkv_track(&video_clone, allocator)
		destroy_dynamic(&tracks_value)
		return {}, aerr
	}
	audio_clone, aclone_err := mkvplan_clone_track(&audio.track, allocator)
	if aclone_err != nil {
		free_mkv_tracks(tracks_value, allocator)
		return {}, aclone_err
	}
	audio_clone.lacing = true
	if aerr := safe_append(&tracks_value, audio_clone); aerr != nil {
		free_mkv_track(&audio_clone, allocator)
		free_mkv_tracks(tracks_value, allocator)
		return {}, aerr
	}
	subs_tracks, serr := subs_mkv_tracks(subtitles, limit_ms, allocator)
	if serr != nil {
		free_mkv_tracks(tracks_value, allocator)
		return {}, serr
	}
	appended_count := 0
	append_err: Error = nil
	for sub_index in 0 ..< len(subs_tracks) {
		if aerr := safe_append(&tracks_value, subs_tracks[sub_index]); aerr != nil {
			append_err = aerr
			break
		}
		appended_count += 1
	}
	if append_err != nil {
		for remaining_index in appended_count ..< len(subs_tracks) {
			free_mkv_track(&subs_tracks[remaining_index], allocator)
		}
		delete(subs_tracks)
		free_mkv_tracks(tracks_value, allocator)
		return {}, append_err
	}
	delete(subs_tracks)
	head_info, herr := mkv_write_header(tracks_value[:], duration_ms, allocator)
	free_mkv_tracks(tracks_value, allocator)
	if herr != nil {
		return {}, herr
	}
	text_blocks, berr := subs_mkv_blocks(subtitles, limit_ms, base_ms, u64(MKVPLAN_AUDIO_TRACK) + 1, allocator)
	if berr != nil {
		free_mkv_header_info(&head_info)
		return {}, berr
	}
	text_clusters, cerr := subs_mkv_clusters(text_blocks[:], allocator)
	free_subs_text_blocks(&text_blocks, allocator)
	if cerr != nil {
		free_mkv_header_info(&head_info)
		return {}, cerr
	}
	dummy_points, derr := make([dynamic]Mkvplan_Cue_Point, 0, len(video.spans), allocator)
	if derr != nil {
		free_subs_text_clusters(&text_clusters)
		free_mkv_header_info(&head_info)
		return {}, derr
	}
	dummy_failed := false
	dummy_err: Error = nil
	for _ in 0 ..< len(video.spans) {
		if aerr := safe_append(&dummy_points, Mkvplan_Cue_Point{time = 0, cluster = 0}); aerr != nil {
			dummy_failed = true
			dummy_err = aerr
			break
		}
	}
	if dummy_failed {
		destroy_dynamic(&dummy_points)
		free_subs_text_clusters(&text_clusters)
		free_mkv_header_info(&head_info)
		return {}, dummy_err
	}
	dummy_bytes, cuerr := mkvplan_cues(dummy_points[:], allocator)
	destroy_dynamic(&dummy_points)
	if cuerr != nil {
		free_subs_text_clusters(&text_clusters)
		free_mkv_header_info(&head_info)
		return {}, cuerr
	}
	cues_len := u64(len(dummy_bytes))
	delete(dummy_bytes)
	start_value, add_ok := checked_add_u64(u64(len(head_info.bytes)), cues_len)
	if !add_ok {
		free_subs_text_clusters(&text_clusters)
		free_mkv_header_info(&head_info)
		return {}, Mux_Error.Overflow
	}
	placement_value, perr := mkvplan_placement(video, audio, text_clusters, start_value, head_info.segment, allocator)
	if perr != nil {
		free_mkv_header_info(&head_info)
		return {}, perr
	}
	bytes_value := head_info.bytes
	head_info.bytes = {}
	segment_value := head_info.segment
	segment_size_at := head_info.segment_size_at
	info_pos := head_info.info_pos
	tracks_pos := head_info.tracks_pos
	free_mkv_header_info(&head_info)
	bytes_len := u64(len(bytes_value))
	if bytes_len < segment_value {
		destroy_dynamic(&bytes_value)
		free_mkvplan_placement(&placement_value)
		return {}, Mux_Error.Overflow
	}
	cues_at := bytes_len - segment_value
	seek_value, serr2 := make([dynamic]byte, 0, 64, allocator)
	if serr2 != nil {
		destroy_dynamic(&bytes_value)
		free_mkvplan_placement(&placement_value)
		return {}, serr2
	}
	if werr := mkv_seek_head(&seek_value, info_pos, tracks_pos, cues_at, allocator); werr != nil {
		delete(seek_value)
		destroy_dynamic(&bytes_value)
		free_mkvplan_placement(&placement_value)
		return {}, werr
	}
	seg_index, ierr := index_from_u64(segment_value)
	if ierr != nil {
		delete(seek_value)
		destroy_dynamic(&bytes_value)
		free_mkvplan_placement(&placement_value)
		return {}, ierr
	}
	seek_len := len(seek_value)
	if seg_index > len(bytes_value) || seek_len > len(bytes_value) - seg_index {
		delete(seek_value)
		destroy_dynamic(&bytes_value)
		free_mkvplan_placement(&placement_value)
		return {}, Mux_Error.Bad_Box_Size
	}
	copy(bytes_value[seg_index:seg_index + seek_len], seek_value[:])
	delete(seek_value)
	if placement_value.end < segment_value {
		destroy_dynamic(&bytes_value)
		free_mkvplan_placement(&placement_value)
		return {}, Mux_Error.Overflow
	}
	size_bytes, zerr := make([dynamic]byte, 0, 8, allocator)
	if zerr != nil {
		destroy_dynamic(&bytes_value)
		free_mkvplan_placement(&placement_value)
		return {}, zerr
	}
	if werr := ebml_put_size_len(&size_bytes, placement_value.end - segment_value, 8); werr != nil {
		delete(size_bytes)
		destroy_dynamic(&bytes_value)
		free_mkvplan_placement(&placement_value)
		return {}, werr
	}
	size_index, ierr2 := index_from_u64(segment_size_at)
	if ierr2 != nil {
		delete(size_bytes)
		destroy_dynamic(&bytes_value)
		free_mkvplan_placement(&placement_value)
		return {}, ierr2
	}
	if size_index > len(bytes_value) || 8 > len(bytes_value) - size_index {
		delete(size_bytes)
		destroy_dynamic(&bytes_value)
		free_mkvplan_placement(&placement_value)
		return {}, Mux_Error.Bad_Box_Size
	}
	copy(bytes_value[size_index:size_index + 8], size_bytes[:])
	delete(size_bytes)
	cue_bytes, cuerr2 := mkvplan_cues(placement_value.points[:], allocator)
	if cuerr2 != nil {
		destroy_dynamic(&bytes_value)
		free_mkvplan_placement(&placement_value)
		return {}, cuerr2
	}
	if u64(len(cue_bytes)) != cues_len {
		delete(cue_bytes)
		destroy_dynamic(&bytes_value)
		free_mkvplan_placement(&placement_value)
		return {}, Mux_Error.Bad_Box_Size
	}
	if aerr := safe_append_slice(&bytes_value, cue_bytes[:]); aerr != nil {
		delete(cue_bytes)
		destroy_dynamic(&bytes_value)
		free_mkvplan_placement(&placement_value)
		return {}, aerr
	}
	delete(cue_bytes)
	video_seconds, sverr := mkvplan_span_seconds(video, duration_ms, allocator)
	if sverr != nil {
		destroy_dynamic(&bytes_value)
		free_mkvplan_placement(&placement_value)
		return {}, sverr
	}
	audio_seconds, saerr := mkvplan_span_seconds(audio, duration_ms, allocator)
	if saerr != nil {
		destroy_dynamic(&video_seconds)
		destroy_dynamic(&bytes_value)
		free_mkvplan_placement(&placement_value)
		return {}, saerr
	}
	layout_value := Mkvplan_Layout{
		head    = bytes_value,
		size    = placement_value.end,
		places  = placement_value.places,
		inserts = placement_value.inserts,
	}
	layout_value.seconds[0] = video_seconds
	layout_value.seconds[1] = audio_seconds
	destroy_dynamic(&placement_value.points)
	return layout_value, nil
}