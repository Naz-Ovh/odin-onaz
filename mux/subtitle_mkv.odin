// Subtitle languages as Matroska text tracks (S_TEXT/UTF8: plain
// UTF-8, one block per cue with a BlockDuration). The classic writer
// interleaves tracks() like any other track; the pair plan puts
// clusters() between the copied spans.

package mux

// SUBS_MAX_CLUSTER_SPAN_MS: cluster-relative block times are 16-bit
// (ms); stay well inside.
SUBS_MAX_CLUSTER_SPAN_MS :: 30_000

// subs_mkv_kept returns a track's cues starting before limit ms, cut
// there, sorted by start. Owned copies.
subs_mkv_kept :: proc(track: ^Subtitle_Track, limit: u64, allocator := context.allocator) -> (kept: [dynamic]Subs_Cue, err: Error) {
	out_values, aerr := make([dynamic]Subs_Cue, 0, len(track.cues), allocator)
	if aerr != nil {
		return {}, aerr
	}
	for cue_value in track.cues {
		if cue_value.start >= limit || cue_value.end <= cue_value.start || len(cue_value.text) == 0 {
			continue
		}
		cloned_text, cerr := strings_clone_view(cue_value.text, allocator)
		if cerr != nil {
			subs_free_cues(&out_values, allocator)
			return {}, cerr
		}
		copied_cue := Subs_Cue{
			start = cue_value.start,
			end = min(cue_value.end, limit),
			text = cloned_text,
		}
		if aerr2 := safe_append(&out_values, copied_cue); aerr2 != nil {
			if len(cloned_text) > 0 {
				delete(cloned_text, allocator)
			}
			subs_free_cues(&out_values, allocator)
			return {}, aerr2
		}
	}
	// Stable insertion sort by start (Rust sort_by_key is stable).
	for i in 1 ..< len(out_values) {
		j := i
		for j > 0 && out_values[j - 1].start > out_values[j].start {
			out_values[j - 1], out_values[j] = out_values[j], out_values[j - 1]
			j -= 1
		}
	}
	return out_values, nil
}

// subs_mkv_entry builds TrackEntry children after the writer's own.
subs_mkv_entry :: proc(track: ^Subtitle_Track, allocator := context.allocator) -> (entry_value: [dynamic]byte, err: Error) {
	out_values, aerr := make([dynamic]byte, 0, 64, allocator)
	if aerr != nil {
		return {}, aerr
	}
	bibliographic, berr := subs_iso639_2b(track.language, allocator)
	if berr != nil {
		delete(out_values)
		return {}, berr
	}
	write_err: Error = nil
	if write_err = ebml_put_string(&out_values, CODEC_ID, "S_TEXT/UTF8"); write_err == nil {
		write_err = ebml_put_string(&out_values, LANGUAGE, bibliographic)
	}
	if len(bibliographic) > 0 {
		delete(bibliographic, allocator)
	}
	if write_err == nil && len(track.language) > 0 {
		write_err = ebml_put_string(&out_values, LANGUAGE_BCP47, track.language)
	}
	if write_err == nil && track.name != nil {
		write_err = ebml_put_string(&out_values, NAME, track.name.(string))
	}
	if write_err == nil {
		default_value: u64 = 0
		if track.default {
			default_value = 1
		}
		write_err = ebml_put_uint(&out_values, FLAG_DEFAULT, default_value)
	}
	if write_err == nil {
		write_err = ebml_put_uint(&out_values, FLAG_FORCED, 0)
	}
	if write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	return out_values, nil
}

// subs_ms_to_ns converts ms to ns, saturating at i64::MAX.
subs_ms_to_ns :: proc(ms_value: u64) -> i64 {
	product, add_ok := checked_mul_u64(ms_value, 1_000_000)
	if !add_ok || product > u64(max(i64)) {
		return max(i64)
	}
	return i64(product)
}

// subs_mkv_tracks builds writer tracks for the classic MKV muxer:
// times in ns from the video's first frame (the muxer places them
// there), text in memory. Languages without cues before limit are
// left out.
subs_mkv_tracks :: proc(subtitles: []Subtitle_Track, limit: u64, allocator := context.allocator) -> (tracks: [dynamic]Mkv_Track, err: Error) {
	out_values, aerr := make([dynamic]Mkv_Track, 0, len(subtitles), allocator)
	if aerr != nil {
		return {}, aerr
	}
	for track_value in subtitles {
		track_copy := track_value
		kept_cues, kerr := subs_mkv_kept(&track_copy, limit, allocator)
		if kerr != nil {
			free_mkv_tracks(out_values, allocator)
			return {}, kerr
		}
		if len(kept_cues) == 0 {
			destroy_dynamic(&kept_cues)
			continue
		}
		last_cue := kept_cues[len(kept_cues) - 1]
		last_duration_value := subs_ms_to_ns(last_cue.end - last_cue.start)
		memory_value, merr := make([dynamic]byte, 0, 256, allocator)
		if merr != nil {
			subs_free_cues(&kept_cues, allocator)
			free_mkv_tracks(out_values, allocator)
			return {}, merr
		}
		frames_value, ferr := make([dynamic]Mkv_Frame, 0, len(kept_cues), allocator)
		if ferr != nil {
			delete(memory_value)
			subs_free_cues(&kept_cues, allocator)
			free_mkv_tracks(out_values, allocator)
			return {}, ferr
		}
		extras_value, xerr := make([dynamic]Mkv_Extra_At, 0, len(kept_cues), allocator)
		if xerr != nil {
			delete(memory_value)
			delete(frames_value)
			subs_free_cues(&kept_cues, allocator)
			free_mkv_tracks(out_values, allocator)
			return {}, xerr
		}
		entry_value, eerr := subs_mkv_entry(&track_copy, allocator)
		if eerr != nil {
			delete(memory_value)
			delete(frames_value)
			delete(extras_value)
			subs_free_cues(&kept_cues, allocator)
			free_mkv_tracks(out_values, allocator)
			return {}, eerr
		}
		codec_clone, cerr := strings_clone_view("S_TEXT/UTF8", allocator)
		if cerr != nil {
			delete(memory_value)
			delete(frames_value)
			delete(extras_value)
			delete(entry_value)
			subs_free_cues(&kept_cues, allocator)
			free_mkv_tracks(out_values, allocator)
			return {}, cerr
		}
		build_failed := false
		build_err: Error = nil
		for cue_value, cue_index in kept_cues {
			text_size, ferr2 := fit_u32_from_u64(u64(len(cue_value.text)))
			if ferr2 != nil {
				build_failed = true
				build_err = ferr2
				break
			}
			frame_value := Mkv_Frame{
				pos = u64(len(memory_value)),
				size = text_size,
				flags = FRAME_KEY | FRAME_GROUP,
				time = subs_ms_to_ns(cue_value.start),
			}
			if aerr2 := safe_append(&frames_value, frame_value); aerr2 != nil {
				build_failed = true
				build_err = aerr2
				break
			}
			if aerr2 := safe_append_slice(&memory_value, transmute([]byte)cue_value.text); aerr2 != nil {
				build_failed = true
				build_err = aerr2
				break
			}
			index_fitted, ferr3 := fit_u32_from_u64(u64(cue_index))
			if ferr3 != nil {
				build_failed = true
				build_err = ferr3
				break
			}
			duration_ns, mul_ok := checked_mul_u64(cue_value.end - cue_value.start, 1_000_000)
			if !mul_ok {
				duration_ns = max(u64)
			}
			extra_raw, rerr := make([dynamic]byte, 0, 0, allocator)
			if rerr != nil {
				build_failed = true
				build_err = rerr
				break
			}
			extra_entry := Mkv_Extra_At{
				index = index_fitted,
				extra = Mkv_Extra{duration = duration_ns, raw = extra_raw},
			}
			if aerr2 := safe_append(&extras_value, extra_entry); aerr2 != nil {
				delete(extra_raw)
				build_failed = true
				build_err = aerr2
				break
			}
		}
		subs_free_cues(&kept_cues, allocator)
		if build_failed {
			delete(memory_value)
			delete(frames_value)
			for i in 0 ..< len(extras_value) {
				free_mkv_extra(&extras_value[i].extra)
			}
			delete(extras_value)
			delete(entry_value)
			if len(codec_clone) > 0 {
				delete(codec_clone, allocator)
			}
			free_mkv_tracks(out_values, allocator)
			return {}, build_err
		}
		mkv_track_value := Mkv_Track{
			kind = Kind.Subtitle,
			input = 0,
			source = Source{kind = Source_Kind.Direct},
			codec = codec_clone,
			entry = entry_value,
			frames = frames_value,
			extras = extras_value,
			last_duration = last_duration_value,
			anchored = false,
			memory = memory_value,
			has_memory = true,
		}
		if aerr := safe_append(&out_values, mkv_track_value); aerr != nil {
			free_mkv_track(&mkv_track_value, allocator)
			free_mkv_tracks(out_values, allocator)
			return {}, aerr
		}
	}
	return out_values, nil
}

// Subs_Text_Block is one cue as a text-cluster block.
Subs_Text_Block :: struct {
	track:    u64,
	start:    u64,
	duration: u64,
	text:     string,
}

free_subs_text_blocks :: proc(blocks: ^[dynamic]Subs_Text_Block, allocator := context.allocator) {
	for block in blocks^ {
		if len(block.text) > 0 {
			delete(block.text, allocator)
		}
	}
	destroy_dynamic(blocks)
}

// subs_mkv_blocks returns every language's cues as text blocks, base
// ms added (the video's first timestamp), in time order. Track
// numbers start at first and only count included languages.
subs_mkv_blocks :: proc(subtitles: []Subtitle_Track, limit: u64, base: u64, first_track: u64, allocator := context.allocator) -> (blocks: [dynamic]Subs_Text_Block, err: Error) {
	out_values, aerr := make([dynamic]Subs_Text_Block, 0, 16, allocator)
	if aerr != nil {
		return {}, aerr
	}
	next_number := first_track
	for track_value in subtitles {
		track_copy := track_value
		kept_cues, kerr := subs_mkv_kept(&track_copy, limit, allocator)
		if kerr != nil {
			free_subs_text_blocks(&out_values, allocator)
			return {}, kerr
		}
		if len(kept_cues) == 0 {
			destroy_dynamic(&kept_cues)
			continue
		}
		number_value := next_number
		next_number += 1
		for cue_value in kept_cues {
			cloned_text, cerr := strings_clone_view(cue_value.text, allocator)
			if cerr != nil {
				subs_free_cues(&kept_cues, allocator)
				free_subs_text_blocks(&out_values, allocator)
				return {}, cerr
			}
			block_value := Subs_Text_Block{
				track = number_value,
				start = base + cue_value.start,
				duration = cue_value.end - cue_value.start,
				text = cloned_text,
			}
			// base + start saturates like Rust saturating_add.
			block_value.start, _ = checked_add_u64(base, cue_value.start)
			if block_value.start < base {
				block_value.start = max(u64)
			}
			if aerr2 := safe_append(&out_values, block_value); aerr2 != nil {
				if len(cloned_text) > 0 {
					delete(cloned_text, allocator)
				}
				subs_free_cues(&kept_cues, allocator)
				free_subs_text_blocks(&out_values, allocator)
				return {}, aerr2
			}
		}
		subs_free_cues(&kept_cues, allocator)
	}
	// Stable sort by (start, track).
	for i in 1 ..< len(out_values) {
		j := i
		for j > 0 && (out_values[j - 1].start > out_values[j].start || (out_values[j - 1].start == out_values[j].start && out_values[j - 1].track > out_values[j].track)) {
			out_values[j - 1], out_values[j] = out_values[j], out_values[j - 1]
			j -= 1
		}
	}
	return out_values, nil
}

// Subs_Text_Cluster is one made cluster: (time ms, bytes).
Subs_Text_Cluster :: struct {
	time:  u64,
	bytes: [dynamic]byte,
}

free_subs_text_clusters :: proc(clusters: ^[dynamic]Subs_Text_Cluster) {
	for cluster_entry in clusters^ {
		cluster_copy := cluster_entry
		destroy_dynamic(&cluster_copy.bytes)
	}
	destroy_dynamic(clusters)
}

// subs_mkv_clusters groups text blocks into clusters of at most
// SUBS_MAX_CLUSTER_SPAN_MS span, in time order.
subs_mkv_clusters :: proc(blocks: []Subs_Text_Block, allocator := context.allocator) -> (clusters: [dynamic]Subs_Text_Cluster, err: Error) {
	out_values, aerr := make([dynamic]Subs_Text_Cluster, 0, 4, allocator)
	if aerr != nil {
		return {}, aerr
	}
	run_start := 0
	for block_index in 0 ..< len(blocks) + 1 {
		flush_now := block_index == len(blocks)
		if !flush_now && block_index > run_start {
			if blocks[block_index].start - blocks[run_start].start > SUBS_MAX_CLUSTER_SPAN_MS {
				flush_now = true
			}
		}
		if !flush_now {
			continue
		}
		if block_index > run_start {
			cluster_value, cerr := subs_mkv_one_cluster(blocks[run_start:block_index], allocator)
			if cerr != nil {
				free_subs_text_clusters(&out_values)
				return {}, cerr
			}
			if aerr2 := safe_append(&out_values, cluster_value); aerr2 != nil {
				destroy_dynamic(&cluster_value.bytes)
				free_subs_text_clusters(&out_values)
				return {}, aerr2
			}
		}
		run_start = block_index
	}
	return out_values, nil
}

subs_mkv_one_cluster :: proc(run: []Subs_Text_Block, allocator := context.allocator) -> (cluster_value: Subs_Text_Cluster, err: Error) {
	time_value: u64 = 0
	if len(run) > 0 {
		time_value = run[0].start
	}
	inner, ierr := make([dynamic]byte, 0, 256, allocator)
	if ierr != nil {
		return {}, ierr
	}
	defer destroy_dynamic(&inner)
	if write_err := ebml_put_uint(&inner, TIMESTAMP, time_value); write_err != nil {
		return {}, write_err
	}
	for block in run {
		if block.track < 1 || block.track > 126 {
			return {}, Mux_Error.Does_Not_Fit
		}
		relative_ms := block.start - time_value
		if relative_ms > u64(max(i16)) {
			return {}, Mux_Error.Does_Not_Fit
		}
		group_inner, gerr := make([dynamic]byte, 0, 64, allocator)
		if gerr != nil {
			return {}, gerr
		}
		block_body, berr := make([dynamic]byte, 0, len(block.text) + 4, allocator)
		if berr != nil {
			delete(group_inner)
			return {}, berr
		}
		write_err: Error = nil
		if write_err = safe_append(&block_body, byte(0x80 | byte(block.track))); write_err == nil {
			write_err = put_i16_be(&block_body, i16(relative_ms))
		}
		if write_err == nil {
			write_err = put_u8(&block_body, 0)
		}
		if write_err == nil {
			write_err = safe_append_slice(&block_body, transmute([]byte)block.text)
		}
		if write_err == nil {
			write_err = ebml_binary(&group_inner, BLOCK, block_body[:])
		}
		delete(block_body)
		if write_err == nil {
			write_err = ebml_put_uint(&group_inner, BLOCK_DURATION, block.duration)
		}
		if write_err != nil {
			delete(group_inner)
			return {}, write_err
		}
		write_err = ebml_binary(&inner, BLOCK_GROUP, group_inner[:])
		if write_err != nil {
			delete(group_inner)
			return {}, write_err
		}
		delete(group_inner)
	}
	out_values, oerr := make([dynamic]byte, 0, len(inner) + 16, allocator)
	if oerr != nil {
		return {}, oerr
	}
	if write_err := ebml_binary(&out_values, CLUSTER, inner[:]); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	return Subs_Text_Cluster{time = time_value, bytes = out_values}, nil
}