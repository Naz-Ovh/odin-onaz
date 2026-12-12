// The demuxed form every input is turned into before writing: tracks
// with a sample table and the timing needed to keep audio and video in
// sync. Tracks built by mp4read own their samples dynamic array, stsd
// slice, and codec string (free them with free_tracks); other builders
// may borrow stsd and codec views instead.

package mux

// Kind is the media kind of a track.
Kind :: enum {
	Video,
	Audio,
	Subtitle,
}

// Sample is one sample (frame) in decode order.
Sample :: struct {
	pos:      u64,
	size:     u32,
	duration: u32,
	cts:      i32,
	sync:     bool,
}

Source_Kind :: enum {
	Direct,
	Ts_Video,
	Ts_Audio,
}

// Source says where a track's sample bytes come from in the copy pass.
// pid is used only for the Ts kinds.
Source :: struct {
	kind: Source_Kind,
	pid:  u16,
}

Timing :: struct {
	// Media time (input timeline, track timescale) where presentation
	// starts: the edit list media_time, or the earliest composition
	// time.
	start: i64,
	// Presentation time in seconds at which start is shown, on a clock
	// shared with the other tracks of the same kind of input (PTS for
	// TS, tfdt plus edit list for MP4). nil: no shared clock (raw ADTS
	// without ID3); the track starts together with the earliest track.
	at: Maybe(f64),
}

LANGUAGE_UND :: 0x55c4

Track :: struct {
	kind:      Kind,
	input:     int,
	source:    Source,
	timescale: u32,
	// stsd body after the full-box header: entry count plus entries.
	stsd: []byte,
	// Sample entry type for reports (avc1, mp4a, ...).
	codec:    string,
	// Packed ISO-639-2/T language (und = 0x55c4).
	language: u16,
	// tkhd width and height, 16.16 fixed point.
	width:    u32,
	height:   u32,
	// Owned samples in decode order; delete with the track allocator.
	samples:   [dynamic]Sample,
	first_dts: i64,
	timing:    Timing,
}

track_media_duration :: proc(track: ^Track) -> u64 {
	// Saturating here affects only timeline durations, never byte sizes.
	total: u64 = 0
	for sample in track.samples {
		total = saturating_add_u64(total, u64(sample.duration))
	}
	return total
}

// track_data_size sums sample sizes in bytes. A byte total uses
// checked arithmetic: an overflowing sum is an error, never saturation.
track_data_size :: proc(track: ^Track) -> (total: u64, err: Error) {
	total = 0
	for sample in track.samples {
		next_total, ok := checked_add_u64(total, u64(sample.size))
		if !ok {
			return 0, Mux_Error.Overflow
		}
		total = next_total
	}
	return total, nil
}

// ticks_seconds converts media ticks to seconds (a zero timescale
// counts as 1, as the readers never emit one).
ticks_seconds :: proc(ticks: i64, timescale: u32) -> f64 {
	return f64(ticks) / f64(max(timescale, u32(1)))
}

// ticks_seconds_u64 is ticks_seconds for unsigned tick counts.
ticks_seconds_u64 :: proc(ticks: u64, timescale: u32) -> f64 {
	return f64(ticks) / f64(max(timescale, u32(1)))
}

track_seconds :: proc(track: ^Track) -> f64 {
	return ticks_seconds_u64(track_media_duration(track), track.timescale)
}

// track_presentation_end is the end of the last presented sample,
// relative to the first sample decode time, in media timescale ticks.
// Arithmetic saturates instead of overflowing on corrupt tables;
// saturation here affects only timestamps, never byte sizes or offsets.
track_presentation_end :: proc(track: ^Track) -> i64 {
	dts: i64 = 0
	end: i64 = 0
	for sample in track.samples {
		presented := saturating_add_i64(saturating_add_i64(dts, i64(sample.cts)), i64(sample.duration))
		if presented > end {
			end = presented
		}
		dts = saturating_add_i64(dts, i64(sample.duration))
	}
	return end
}

// track_first_pts is the earliest composition time on the input timeline
// among the first 64 samples (B-frame reordering reaches a few frames).
// Saturating arithmetic here affects only timestamps, never byte sizes.
track_first_pts :: proc(track: ^Track) -> i64 {
	dts := track.first_dts
	earliest := max(i64)
	limit := min(len(track.samples), 64)
	for i in 0 ..< limit {
		sample := track.samples[i]
		pts := saturating_add_i64(dts, i64(sample.cts))
		if pts < earliest {
			earliest = pts
		}
		dts = saturating_add_i64(dts, i64(sample.duration))
	}
	if earliest == max(i64) {
		return track.first_dts
	}
	return earliest
}

// Align_Edit is the per-track alignment result: an empty edit (delay)
// in seconds and the media offset of the edit start.
Align_Edit :: struct {
	empty_seconds: f64,
	media_offset:  i64,
}

// track_align computes, per output track, the empty edit seconds and
// the media time of the edit start relative to the first sample.
// Gaps over 10 s between anchored tracks mean the inputs do not share
// a clock; then every track simply starts together and the returned
// warnings record Unrelated_Clocks (the Rust original logged this).
track_align :: proc(tracks: []Track, allocator := context.allocator) -> (edits: [dynamic]Align_Edit, warnings: Mux_Warnings, err: Error) {
	anchored_count := 0
	earliest := max(f64)
	latest := min(f64)
	for track in tracks {
		at_value := track.timing.at
		if at_value != nil {
			anchored_count += 1
			value := at_value.(f64)
			if value < earliest {
				earliest = value
			}
			if value > latest {
				latest = value
			}
		}
	}
	shared := anchored_count > 1 && latest - earliest <= 10.0
	if anchored_count > 1 && !shared {
		warnings_add(&warnings, Warning_Code.Unrelated_Clocks, 1)
	}
	out, aerr := make([dynamic]Align_Edit, 0, len(tracks), allocator)
	if aerr != nil {
		return {}, warnings, aerr
	}
	for track in tracks {
		empty_seconds := 0.0
		at_value := track.timing.at
		if at_value != nil && shared {
			empty_seconds = at_value.(f64) - earliest
		}
		media_offset := saturating_sub_i64(track.timing.start, track.first_dts)
		if media_offset < 0 {
			media_offset = 0
		}
		if empty_seconds < 0.001 {
			empty_seconds = 0
		}
		if serr := safe_append(&out, Align_Edit{empty_seconds = empty_seconds, media_offset = media_offset}); serr != nil {
			delete(out)
			return {}, warnings, serr
		}
	}
	return out, warnings, nil
}