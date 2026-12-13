// The output planned from two indexed files: ftyp, the merged moov,
// a sidx over the video track, where every source fragment goes, and
// the mfra.

package mux

FMP4_VIDEO_TRACK :: 1
FMP4_AUDIO_TRACK :: 2

// Fmp4_Place is where one source fragment lands in the output.
Fmp4_Place :: struct {
	src:   u64,
	len:   u64,
	dst:   u64,
	order: u32,
}

// Fmp4_Layout is the planned output file. head and tail are owned
// bytes; places[0] is video, places[1] is audio, in source order.
Fmp4_Layout :: struct {
	head:    [dynamic]byte,
	tail:    [dynamic]byte,
	tail_at: u64,
	size:    u64,
	places:  [2][dynamic]Fmp4_Place,
}

free_fmp4_layout :: proc(layout: ^Fmp4_Layout) {
	destroy_dynamic(&layout.head)
	destroy_dynamic(&layout.tail)
	destroy_dynamic(&layout.places[0])
	destroy_dynamic(&layout.places[1])
}

// fmp4_plan_pair plans the output for a video and an audio file.
// Each audio fragment goes after the last video fragment that starts
// at or before it.
fmp4_plan_pair :: proc(video: ^Fmp4_Indexed, audio: ^Fmp4_Indexed, allocator := context.allocator) -> (layout: Fmp4_Layout, err: Error) {
	slots, serr := make([dynamic]int, 0, len(audio.fragments), allocator)
	if serr != nil {
		return {}, serr
	}
	defer destroy_dynamic(&slots)
	for audio_fragment in audio.fragments {
		// First video fragment starting after this audio fragment in
		// seconds (u128 cross-multiplication, as in Rust).
		lo := 0
		hi := len(video.fragments)
		for lo < hi {
			mid := lo + (hi - lo) / 2
			cmp_left := u128(video.fragments[mid].start) * u128(audio.timescale)
			cmp_right := u128(audio_fragment.start) * u128(video.timescale)
			if cmp_left <= cmp_right {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		slot := lo - 1
		if slot < 0 {
			slot = 0
		}
		if aerr := safe_append(&slots, slot); aerr != nil {
			return {}, aerr
		}
	}
	head_value, herr := fmp4_write_ftyp(video, audio, allocator)
	if herr != nil {
		return {}, herr
	}
	layout.head = head_value
	merged_moov, merr := fmp4_merged_moov(video, audio, allocator)
	if merr != nil {
		free_fmp4_layout(&layout)
		return {}, merr
	}
	if aerr := safe_append_slice(&layout.head, merged_moov[:]); aerr != nil {
		delete(merged_moov)
		free_fmp4_layout(&layout)
		return {}, aerr
	}
	delete(merged_moov)
	if len(video.fragments) > int(max(u16)) {
		free_fmp4_layout(&layout)
		return {}, Mux_Error.Does_Not_Fit
	}
	count16 := u16(len(video.fragments))
	if len(video.fragments) == 0 {
		free_fmp4_layout(&layout)
		return {}, Mux_Error.Bad_Sample_Table
	}
	first_start := video.fragments[0].start
	sidx_len: u64 = 40 + 12 * u64(count16)
	pos, add_ok := checked_add_u64(u64(len(layout.head)), sidx_len)
	if !add_ok {
		free_fmp4_layout(&layout)
		return {}, Mux_Error.Overflow
	}
	video_places, verr := make([dynamic]Fmp4_Place, 0, len(video.fragments), allocator)
	if verr != nil {
		free_fmp4_layout(&layout)
		return {}, verr
	}
	layout.places[0] = video_places
	audio_places, aerr2 := make([dynamic]Fmp4_Place, 0, len(audio.fragments), allocator)
	if aerr2 != nil {
		free_fmp4_layout(&layout)
		return {}, aerr2
	}
	layout.places[1] = audio_places
	sizes, serr2 := make([dynamic]u32, 0, len(video.fragments), allocator)
	if serr2 != nil {
		free_fmp4_layout(&layout)
		return {}, serr2
	}
	defer destroy_dynamic(&sizes)
	order_value: u32 = 0
	audio_index := 0
	for video_index in 0 ..< len(video.fragments) {
		video_fragment := &video.fragments[video_index]
		group_start := pos
		if perr := fmp4_append_place(&layout, 0, video_fragment.offset, video_fragment.size, &pos, &order_value); perr != nil {
			free_fmp4_layout(&layout)
			return {}, perr
		}
		for audio_index < len(slots) && slots[audio_index] == video_index {
			audio_fragment := &audio.fragments[audio_index]
			if perr := fmp4_append_place(&layout, 1, audio_fragment.offset, audio_fragment.size, &pos, &order_value); perr != nil {
				free_fmp4_layout(&layout)
				return {}, perr
			}
			audio_index += 1
		}
		group_size := pos - group_start
		if group_size > u64(max(i32)) {
			free_fmp4_layout(&layout)
			return {}, Mux_Error.Overflow
		}
		if aerr := safe_append(&sizes, u32(group_size)); aerr != nil {
			free_fmp4_layout(&layout)
			return {}, aerr
		}
	}
	sidx_err := fmp4_write_sidx(&layout.head, video, sizes[:], first_start, count16)
	if sidx_err != nil {
		free_fmp4_layout(&layout)
		return {}, sidx_err
	}
	if len(layout.places[0]) == 0 || layout.places[0][0].dst != u64(len(layout.head)) {
		free_fmp4_layout(&layout)
		return {}, Mux_Error.Bad_Box_Size
	}
	tail_value, terr := fmp4_write_mfra(video, audio, &layout.places, allocator)
	if terr != nil {
		free_fmp4_layout(&layout)
		return {}, terr
	}
	layout.tail = tail_value
	layout.tail_at = pos
	total_size, add_ok2 := checked_add_u64(pos, u64(len(layout.tail)))
	if !add_ok2 {
		free_fmp4_layout(&layout)
		return {}, Mux_Error.Overflow
	}
	layout.size = total_size
	return layout, nil
}

fmp4_append_place :: proc(layout: ^Fmp4_Layout, track_index: int, src: u64, length: u64, pos: ^u64, order: ^u32) -> Error {
	place := Fmp4_Place{src = src, len = length, dst = pos^, order = order^}
	if aerr := safe_append(&layout.places[track_index], place); aerr != nil {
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

fmp4_write_sidx :: proc(head: ^[dynamic]byte, video: ^Fmp4_Indexed, sizes: []u32, first_start: u64, count16: u16) -> Error {
	sidx_start, berr := box_begin_full(head, make_fourcc('s', 'i', 'd', 'x'), 1, 0)
	if berr != nil {
		return berr
	}
	if write_err := put_u32_be(head, FMP4_VIDEO_TRACK); write_err != nil {
		return write_err
	}
	if write_err := put_u32_be(head, video.timescale); write_err != nil {
		return write_err
	}
	if write_err := put_u64_be(head, first_start); write_err != nil {
		return write_err
	}
	if write_err := put_u64_be(head, 0); write_err != nil {
		return write_err
	}
	if write_err := put_u16_be(head, 0); write_err != nil {
		return write_err
	}
	if write_err := put_u16_be(head, count16); write_err != nil {
		return write_err
	}
	for fragment, i in video.fragments {
		if write_err := put_u32_be(head, sizes[i]); write_err != nil {
			return write_err
		}
		duration_capped: u32 = max(u32)
		if fragment.duration <= u64(max(u32)) {
			duration_capped = u32(fragment.duration)
		}
		if write_err := put_u32_be(head, duration_capped); write_err != nil {
			return write_err
		}
		if write_err := put_u32_be(head, fragment.sap); write_err != nil {
			return write_err
		}
	}
	return box_end(head, sidx_start)
}

// fmp4_write_ftyp builds the output ftyp: isom/iso6/iso5/mp41 plus the
// inputs' codec brands that are not DASH segment brands.
fmp4_write_ftyp :: proc(video: ^Fmp4_Indexed, audio: ^Fmp4_Indexed, allocator := context.allocator) -> (ftyp: [dynamic]byte, err: Error) {
	brands, berr := make([dynamic][4]byte, 0, 8, allocator)
	if berr != nil {
		return {}, berr
	}
	defer destroy_dynamic(&brands)
	base_brands := [4][4]byte{
		make_fourcc('i', 's', 'o', 'm'),
		make_fourcc('i', 's', 'o', '6'),
		make_fourcc('i', 's', 'o', '5'),
		make_fourcc('m', 'p', '4', '1'),
	}
	for brand in base_brands {
		if aerr := safe_append(&brands, brand); aerr != nil {
			return {}, aerr
		}
	}
	inputs := [2]^Fmp4_Indexed{video, audio}
	for input in inputs {
		payload, _, perr := fmp4_box_payload(input.ftyp[:])
		if perr != nil {
			return {}, perr
		}
		reader := buf_new(payload)
		if serr := buf_skip(&reader, 8); serr != nil {
			return {}, serr
		}
		for buf_remaining(&reader) >= 4 {
			brand_raw, terr := buf_take(&reader, 4)
			if terr != nil {
				return {}, terr
			}
			brand: [4]byte
			copy(brand[:], brand_raw)
			if fmp4_brand_seen(brands[:], brand) {
				continue
			}
			if equal_fourcc(brand, "dash") || equal_fourcc(brand, "msdh") || equal_fourcc(brand, "msix") {
				continue
			}
			if aerr := safe_append(&brands, brand); aerr != nil {
				return {}, aerr
			}
		}
	}
	out_values, oerr := make([dynamic]byte, 0, 32, allocator)
	if oerr != nil {
		return {}, oerr
	}
	ftyp_start, berr2 := box_begin(&out_values, make_fourcc('f', 't', 'y', 'p'))
	if berr2 != nil {
		delete(out_values)
		return {}, berr2
	}
	if write_err := safe_append_slice(&out_values, []byte{'i', 's', 'o', 'm'}); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := put_u32_be(&out_values, 0x200); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	for brand in brands {
		brand_value := brand
		if write_err := safe_append_slice(&out_values, brand_value[:]); write_err != nil {
			delete(out_values)
			return {}, write_err
		}
	}
	if write_err := box_end(&out_values, ftyp_start); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	return out_values, nil
}

fmp4_brand_seen :: proc(brands: [][4]byte, wanted: [4]byte) -> bool {
	for brand in brands {
		if brand == wanted {
			return true
		}
	}
	return false
}

