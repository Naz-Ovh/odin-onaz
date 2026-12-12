// The demuxed form of a Matroska/WebM track: frames, BlockGroup
// extras, flags, and what is not copied to a new file. Ownership:
// codec string, entry bytes, frames, extras (with their raw bytes),
// and memory bytes are all owned by the track.

package mux

// Frame flags: the SimpleBlock flag bits, plus FRAME_GROUP (the frame
// has an Extra and is written as a BlockGroup; a reserved SimpleBlock
// bit that is never written).
FRAME_KEY :: 0x80
FRAME_INVISIBLE :: 0x08
FRAME_LACING :: 0x06
FRAME_DISCARDABLE :: 0x01
FRAME_GROUP :: 0x10

// MKV_MAX_META bounds a loaded master element (Info, Tracks, ...).
MKV_MAX_META :: 16 << 20
// MKV_MAX_EXTRA bounds copied BlockGroup children other than the Block.
MKV_MAX_EXTRA :: 1 << 20

// Mkv_Frame is one block (frame, or several laced frames) in storage
// order.
Mkv_Frame :: struct {
	// Position of the frame data in the input (after the block header,
	// lacing header included).
	pos:   u64,
	size:  u32,
	flags: u8,
	// Presentation time in nanoseconds on the input clock.
	time:  i64,
}

// Mkv_Extra is what a BlockGroup carries besides its Block.
Mkv_Extra :: struct {
	// BlockDuration, nanoseconds.
	duration:  Maybe(u64),
	// ReferenceBlock, nanoseconds relative to the frame.
	reference: Maybe(i64),
	// Other children copied as is (DiscardPadding, BlockAdditions, ...).
	raw: [dynamic]byte,
}

// Mkv_Extra_At is one frame's BlockGroup data by frame index.
Mkv_Extra_At :: struct {
	index: u32,
	extra: Mkv_Extra,
}

// Mkv_Track is a track ready for the Matroska writer.
Mkv_Track :: struct {
	kind:   Kind,
	input:  int,
	source: Source,
	// Matroska CodecID (V_VP9, A_OPUS, ...), owned.
	codec: string,
	// TrackEntry children written as is after the ones the writer sets
	// (TrackNumber, TrackUID, TrackType, FlagLacing).
	entry: [dynamic]byte,
	lacing: bool,
	frames: [dynamic]Mkv_Frame,
	// BlockGroup data by frame index, in frame order.
	extras: [dynamic]Mkv_Extra_At,
	// Duration of the last frame, nanoseconds.
	last_duration: i64,
	// The times are on a clock shared with the other inputs.
	anchored: bool,
	// Frame bytes held in memory (subtitle text) when has_memory:
	// Frame.pos indexes this instead of the input.
	memory:     [dynamic]byte,
	has_memory: bool,
}

mkv_track_data_size :: proc(track: ^Mkv_Track) -> (total: u64, err: Error) {
	total = 0
	for frame in track.frames {
		next_total, add_ok := checked_add_u64(total, u64(frame.size))
		if !add_ok {
			return 0, Mux_Error.Overflow
		}
		total = next_total
	}
	return total, nil
}

// mkv_track_extra_at returns the BlockGroup data of a frame index.
mkv_track_extra_at :: proc(track: ^Mkv_Track, frame_index: int) -> (extra: ^Mkv_Extra, found: bool) {
	if frame_index < 0 || u64(frame_index) > u64(max(u32)) {
		return nil, false
	}
	for i in 0 ..< len(track.extras) {
		if track.extras[i].index == u32(frame_index) {
			return &track.extras[i].extra, true
		}
	}
	return nil, false
}

free_mkv_extra :: proc(extra: ^Mkv_Extra) {
	destroy_dynamic(&extra.raw)
}

free_mkv_track :: proc(track: ^Mkv_Track, allocator := context.allocator) {
	if len(track.codec) > 0 {
		delete(track.codec, allocator)
	}
	track.codec = ""
	destroy_dynamic(&track.entry)
	destroy_dynamic(&track.frames)
	for i in 0 ..< len(track.extras) {
		free_mkv_extra(&track.extras[i].extra)
	}
	destroy_dynamic(&track.extras)
	destroy_dynamic(&track.memory)
}

free_mkv_tracks :: proc(tracks: [dynamic]Mkv_Track, allocator := context.allocator) {
	for i in 0 ..< len(tracks) {
		free_mkv_track(&tracks[i], allocator)
	}
	if cap(tracks) > 0 {
		delete(tracks)
	}
}

// Mkv_Parsed is per-track parse state.
Mkv_Parsed :: struct {
	track:           Mkv_Track,
	default_duration: Maybe(u64),
	// Frames in the last block (lacing).
	last_lace: u32,
}

// mkv_id_is_copied reports whether a TrackEntry child is copied to a
// new file (the writer sets number/uid/type/lacing itself, and
// operations, scales, Void and CRC-32 make no sense copied).
mkv_id_is_copied :: proc(id: u32) -> bool {
	switch id {
	case TRACK_NUMBER, TRACK_UID, TRACK_TYPE, FLAG_LACING, TRACK_OPERATION, TRACK_TRANSLATE, TRACK_OVERLAY, ATTACHMENT_LINK, TRACK_TIMESTAMP_SCALE, VOID, 0xbf:
		return false
	case:
		return true
	}
}

// mkv_extra_scaled converts source ticks to nanoseconds (scale ns per
// tick, > 0). Saturating multiplication affects only these times.
mkv_extra_scaled :: proc(extra: Mkv_Extra, scale: i64) -> Mkv_Extra {
	result := extra
	if result.duration != nil {
		result.duration = saturating_mul_u64(result.duration.(u64), u64(scale))
	}
	if result.reference != nil {
		result.reference = saturating_mul_i64(result.reference.(i64), scale)
	}
	return result
}

saturating_mul_u64 :: proc "contextless" (a, b: u64) -> u64 {
	product, ok := checked_mul_u64(a, b)
	if !ok {
		return max(u64)
	}
	return product
}