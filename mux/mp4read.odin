// MP4 input index pass: walk the top-level boxes of one MP4/fMP4 input
// and turn each trak into a Track. Only boxes are read (moov/moof
// bodies are loaded whole, bounded by MAX_META_BOX); sample bytes stay
// in place and are copied later. A cut-off last box keeps the samples
// that are complete.

package mux

import "core:encoding/endian"
import "core:math/bits"

// MAX_META_BOX bounds a loaded moov/moof body.
MAX_META_BOX :: 256 << 20

// MAX_GAP_SECONDS: tfdt jumps up to this many seconds are filled by
// stretching the last sample; larger ones are discontinuities.
MAX_GAP_SECONDS :: 10

// Defaults holds trex/tfhd sample defaults for one track.
Defaults :: struct {
	duration: u32,
	size:     u32,
	flags:    u32,
}

// Edit_Entry is one elst entry: segment duration in movie timescale
// and media time in track timescale (-1 marks an empty edit).
Edit_Entry :: struct {
	duration: u64,
	media:    i64,
}

// Fragment_Entry is (first sample index, tfdt) of one moof fragment.
Fragment_Entry :: struct {
	first_index: int,
	tfdt:        i64,
}

// Mp4_Trak is the in-progress index form of one trak, before finish
// turns it into a Track. It owns its dynamics, stsd slice, and codec
// string; destroy_mp4_trak releases whatever is still attached
// (finish transfers samples/stsd/codec out by zeroing them here).
Mp4_Trak :: struct {
	id:        u32,
	kind:      Maybe(Kind),
	timescale: u32,
	language:  u16,
	width:     u32,
	height:    u32,
	stsd:      []byte,
	codec:     string,
	edits:     [dynamic]Edit_Entry,
	samples:   [dynamic]Sample,
	trex:      Defaults,
	fragments: [dynamic]Fragment_Entry,
}

destroy_dynamic :: proc(dyn: ^[dynamic]$E) {
	if cap(dyn^) > 0 {
		delete(dyn^)
	}
	dyn^ = {}
}

destroy_mp4_trak :: proc(trak: ^Mp4_Trak, allocator := context.allocator) {
	destroy_dynamic(&trak.samples)
	destroy_dynamic(&trak.edits)
	destroy_dynamic(&trak.fragments)
	if len(trak.stsd) > 0 {
		delete(trak.stsd, allocator)
	}
	trak.stsd = nil
	if len(trak.codec) > 0 {
		delete(trak.codec, allocator)
	}
	trak.codec = ""
}

destroy_mp4_traks :: proc(traks: []Mp4_Trak, allocator := context.allocator) {
	for i in 0 ..< len(traks) {
		destroy_mp4_trak(&traks[i], allocator)
	}
}

free_one_track :: proc(track: Track, allocator := context.allocator) {
	if cap(track.samples) > 0 {
		delete(track.samples)
	}
	if len(track.stsd) > 0 {
		delete(track.stsd, allocator)
	}
	if len(track.codec) > 0 {
		delete(track.codec, allocator)
	}
}

// free_tracks releases a track list from mp4_read and everything each
// track owns (samples, stsd, codec), using the mp4_read allocator.
free_tracks :: proc(tracks: [dynamic]Track, allocator := context.allocator) {
	for track in tracks {
		free_one_track(track, allocator)
	}
	if cap(tracks) > 0 {
		delete(tracks)
	}
}

// mp4_read indexes every audio and video track of an MP4 input. The
// returned tracks own their samples, stsd, and codec allocations,
// freed with free_tracks. input_index is stored on each Track. Data
// the Rust original warned about while dropping (truncated boxes,
// samples past the end of a truncated file, chunk tables covering
// fewer samples than declared) is counted in the returned warnings
// instead of being logged, including on error returns.
mp4_read :: proc(input: Input, input_index: int, allocator := context.allocator) -> (tracks: [dynamic]Track, warnings: Mux_Warnings, err: Error) {
	reader, rerr := concat_reader_open(input, allocator)
	if rerr != nil {
		return {}, warnings, rerr
	}
	defer concat_reader_close(&reader)
	total := reader.total
	traks, terr := make([dynamic]Mp4_Trak, 0, 4, allocator)
	if terr != nil {
		return {}, warnings, terr
	}
	defer {
		destroy_mp4_traks(traks[:], allocator)
		if cap(traks) > 0 {
			delete(traks)
		}
	}
	pos: u64 = 0
	current: u64 = 0
	movie_timescale: u32 = 1000
	have_moov := false
	for total - pos >= 8 {
		if serr := concat_reader_seek_to(&reader, &current, pos); serr != nil {
			return {}, warnings, serr
		}
		head: [16]byte
		if rerr2 := concat_reader_read_exact(&reader, head[:8]); rerr2 != nil {
			return {}, warnings, rerr2
		}
		current += 8
		kind: [4]byte
		copy(kind[:], head[4:8])
		size32_value, _ := endian.get_u32(head[:4], .Big)
		header_size: u64 = 8
		box_size: u64 = u64(size32_value)
		if size32_value == 0 {
			box_size = total - pos
		} else if size32_value == 1 {
			if rerr3 := concat_reader_read_exact(&reader, head[8:16]); rerr3 != nil {
				return {}, warnings, rerr3
			}
			current += 8
			header_size = 16
			box_size, _ = endian.get_u64(head[8:16], .Big)
		}
		if box_size < header_size {
			return {}, warnings, Mux_Error.Bad_Box_Size
		}
		end_pos, end_ok := checked_add_u64(pos, box_size)
		truncated := !end_ok || end_pos > total
		is_moov := equal_fourcc(kind, "moov")
		is_moof := equal_fourcc(kind, "moof")
		if (is_moov || is_moof) && !truncated {
			body_size := box_size - header_size
			if body_size > MAX_META_BOX {
				return {}, warnings, Mux_Error.Box_Too_Large
			}
			body_len, ierr := index_from_u64(body_size)
			if ierr != nil {
				return {}, warnings, ierr
			}
			body, berr := make([]byte, body_len, allocator)
			if berr != nil {
				return {}, warnings, berr
			}
			if rerr4 := concat_reader_read_exact(&reader, body); rerr4 != nil {
				delete(body, allocator)
				return {}, warnings, rerr4
			}
			current += u64(body_len)
			if is_moov {
				// Repeated init sections (HLS discontinuities) are ignored.
				if !have_moov {
					mtimescale, merr := parse_mp4_moov(body, total, &traks, &warnings, allocator)
					delete(body, allocator)
					if merr != nil {
						return {}, warnings, merr
					}
					movie_timescale = mtimescale
					have_moov = true
				} else {
					delete(body, allocator)
				}
			} else {
				if !have_moov {
					delete(body, allocator)
					return {}, warnings, Mux_Error.Moof_Before_Moov
				}
				merr := parse_mp4_moof(body, pos, total, traks[:], allocator)
				delete(body, allocator)
				if merr != nil {
					return {}, warnings, merr
				}
			}
		}
		if truncated {
			// A cut-off last box (incomplete download): keep what we
			// have, and count it instead of logging (as Rust did).
			warnings_add(&warnings, Warning_Code.Truncated_Box, 1)
			break
		}
		pos = end_pos
	}
	if !have_moov {
		return {}, warnings, Mux_Error.No_Moov
	}
	out, oerr := make([dynamic]Track, 0, len(traks), allocator)
	if oerr != nil {
		return {}, warnings, oerr
	}
	finished_ok := true
	finish_err: Error = nil
	for i in 0 ..< len(traks) {
		trak := &traks[i]
		kind_maybe := trak.kind
		if kind_maybe == nil {
			continue
		}
		if len(trak.samples) == 0 {
			continue
		}
		if trak.codec == "encv" || trak.codec == "enca" {
			finished_ok = false
			finish_err = Mux_Error.Protected_Content
			break
		}
		finished_track, ferr := mp4_finish(trak, kind_maybe.(Kind), movie_timescale, total, input_index, &warnings)
		if ferr != nil {
			finished_ok = false
			finish_err = ferr
			break
		}
		if aerr := safe_append(&out, finished_track); aerr != nil {
			// finish zeroed the trak fields it transferred, so freeing
			// the track here cannot double-free through the trak.
			free_one_track(finished_track, allocator)
			finished_ok = false
			finish_err = aerr
			break
		}
	}
	if !finished_ok {
		free_tracks(out, allocator)
		return {}, warnings, finish_err
	}
	return out, warnings, nil
}

// mp4_finish turns an indexed trak into a Track, transferring samples,
// stsd, and codec ownership to the result (the trak fields are
// zeroed). Samples lying past the end of a truncated file are dropped;
// if none remain that is an error and the trak still owns everything.
mp4_finish :: proc(trak: ^Mp4_Trak, kind: Kind, movie_timescale: u32, total: u64, input_index: int, warnings: ^Mux_Warnings) -> (track: Track, err: Error) {
	cut := -1
	for i in 0 ..< len(trak.samples) {
		sample := trak.samples[i]
		sample_end, add_ok := checked_add_u64(sample.pos, u64(sample.size))
		if !add_ok || sample_end > total {
			cut = i
			break
		}
	}
	if cut >= 0 {
		// Drop samples past the end and count them (the Rust original
		// warned by track id), plus fragments starting at or after the
		// cut.
		warnings_add(warnings, Warning_Code.Samples_Past_End, u64(len(trak.samples) - cut))
		if rerr := resize(&trak.samples, cut); rerr != nil {
			return {}, rerr
		}
		write_index := 0
		for read_index in 0 ..< len(trak.fragments) {
			fragment := trak.fragments[read_index]
			if fragment.first_index < cut {
				trak.fragments[write_index] = fragment
				write_index += 1
			}
		}
		if rerr := resize(&trak.fragments, write_index); rerr != nil {
			return {}, rerr
		}
		if len(trak.samples) == 0 {
			return {}, Mux_Error.Bad_Sample_Table
		}
	}
	first_dts: i64 = 0
	if len(trak.fragments) > 0 {
		first_dts = trak.fragments[0].tfdt
	}
	mp4_fill_fragment_gaps(trak, first_dts)
	out := Track{
		kind = kind,
		input = input_index,
		source = Source{kind = Source_Kind.Direct},
		timescale = max(trak.timescale, u32(1)),
		stsd = trak.stsd,
		codec = trak.codec,
		language = trak.language,
		width = trak.width,
		height = trak.height,
		samples = trak.samples,
		first_dts = first_dts,
	}
	trak.samples = {}
	trak.stsd = nil
	trak.codec = ""
	// Leading empty edits delay the track; the first media edit says
	// where its presentation starts. Later edits (cuts) are not kept.
	delay_ticks: u64 = 0
	for edit in trak.edits {
		if edit.media != -1 {
			break
		}
		// Saturating affects only this timeline delay, never byte sizes.
		delay_ticks = saturating_add_u64(delay_ticks, edit.duration)
	}
	delay_i64 := i64(max(i64))
	if delay_ticks <= u64(max(i64)) {
		delay_i64 = i64(delay_ticks)
	}
	delay_seconds := ticks_seconds(delay_i64, movie_timescale)
	media_start: Maybe(i64)
	for edit in trak.edits {
		if edit.media >= 0 {
			media_start = edit.media
			break
		}
	}
	if media_start != nil {
		out.timing = Timing{start = media_start.(i64), at = delay_seconds}
	} else {
		start := track_first_pts(&out)
		out.timing = Timing{start = start, at = delay_seconds + ticks_seconds(start, out.timescale)}
	}
	return out, nil
}

// mp4_fill_fragment_gaps stretches the sample before a fragment whose
// tfdt is later than the running decode time, so gaps keep their
// length (and A/V stay in sync). Saturating arithmetic here affects
// only timestamps, never byte sizes or offsets.
mp4_fill_fragment_gaps :: proc(trak: ^Mp4_Trak, first_dts: i64) {
	max_gap := i64(MAX_GAP_SECONDS) * i64(trak.timescale)
	dts := first_dts
	fragment_index := 1
	for i in 0 ..< len(trak.samples) {
		for fragment_index < len(trak.fragments) {
			fragment := trak.fragments[fragment_index]
			if fragment.first_index > i {
				break
			}
			fragment_index += 1
			gap := saturating_sub_i64(fragment.tfdt, dts)
			if fragment.first_index == i && i > 0 && gap > 0 && gap <= max_gap {
				add_ticks: u32 = max(u32)
				if gap <= i64(max(u32)) {
					add_ticks = u32(gap)
				}
				previous := &trak.samples[i - 1]
				stretched, overflow := bits.overflowing_add(previous.duration, add_ticks)
				if overflow {
					previous.duration = max(u32)
				} else {
					previous.duration = stretched
				}
				dts = fragment.tfdt
			}
		}
		dts = saturating_add_i64(dts, i64(trak.samples[i].duration))
	}
}