// A copied span made part of the output: every block's track number set
// to the output track's (same byte size, so nothing moves).

package mux

import "core:os"

// mkvplan_one_byte is a track number that fits a one-byte vint:
// 0..=126 (127 is the all-ones "unknown" value).
mkvplan_one_byte :: proc(number: u64) -> (fitted: byte, ok: bool) {
	if number > 126 {
		return 0, false
	}
	return byte(number), true
}

// mkvplan_patch_span sets track number to in the blocks of track from
// in the span at place.dst of file. The whole span is read into memory
// (as in Rust), its track bytes updated, and it is written back.
mkvplan_patch_span :: proc(file: ^os.File, place: ^Fmp4_Place, from: u64, to: u64, allocator := context.allocator) -> Error {
	if from == to {
		return nil
	}
	to_byte, to_ok := mkvplan_one_byte(to)
	if !to_ok {
		return Mux_Error.Does_Not_Fit
	}
	length_int, ierr := index_from_u64(place.len)
	if ierr != nil {
		return ierr
	}
	data_value, aerr := make([]byte, length_int, allocator)
	if aerr != nil {
		return aerr
	}
	defer delete(data_value, allocator)
	if rerr := fmp4_read_at_exact(file, data_value, place.dst); rerr != nil {
		return rerr
	}
	found_values, ferr := mkvplan_track_bytes(data_value, from, allocator)
	if ferr != nil {
		return ferr
	}
	defer delete(found_values)
	if len(found_values) == 0 {
		return nil
	}
	for at in found_values {
		data_value[at] = 0x80 | to_byte
	}
	return fmp4_write_at_exact(file, data_value, place.dst)
}

// mkvplan_track_bytes returns the offsets of the track-number bytes of
// track from's blocks in data (whole clusters, and whatever else sits
// between them). An element of unknown size, a cut element, or a
// broken size is an error.
mkvplan_track_bytes :: proc(data: []byte, from: u64, allocator := context.allocator) -> (offsets: [dynamic]int, err: Error) {
	from_byte, from_ok := mkvplan_one_byte(from)
	if !from_ok {
		return {}, Mux_Error.Does_Not_Fit
	}
	found_values, aerr := make([dynamic]int, 0, 16, allocator)
	if aerr != nil {
		return {}, aerr
	}
	at := 0
	for at < len(data) {
		element_id, element_body, element_size, element_ok := mkvplan_element(data, at)
		if !element_ok || element_size == nil {
			destroy_dynamic(&found_values)
			return {}, Mux_Error.Bad_Ebml_Size
		}
		end_value, end_ok := mkvplan_body_end(element_body, element_size.(u64))
		if !end_ok || end_value > len(data) {
			destroy_dynamic(&found_values)
			return {}, Mux_Error.Element_Overruns_Parent
		}
		if element_id == CLUSTER {
			if cerr := mkvplan_patch_cluster(data[:end_value], element_body, from_byte, &found_values); cerr != nil {
				destroy_dynamic(&found_values)
				return {}, cerr
			}
		}
		at = end_value
	}
	return found_values, nil
}

// mkvplan_patch_cluster collects the track bytes of one cluster's
// blocks. data is the span sliced to the cluster's end, so offsets in
// found are offsets into the span.
mkvplan_patch_cluster :: proc(data: []byte, start_at: int, from_byte: byte, found_values: ^[dynamic]int) -> Error {
	at := start_at
	for at < len(data) {
		element_id, element_body, element_size, element_ok := mkvplan_element(data, at)
		if !element_ok || element_size == nil {
			return Mux_Error.Bad_Ebml_Size
		}
		end_value, end_ok := mkvplan_body_end(element_body, element_size.(u64))
		if !end_ok {
			return Mux_Error.Overflow
		}
		switch element_id {
		case SIMPLE_BLOCK:
			if berr := mkvplan_patch_block(data, element_body, from_byte, found_values); berr != nil {
				return berr
			}
		case BLOCK_GROUP:
			child_at := element_body
			for child_at < end_value {
				inner_id, inner_body, inner_size, inner_ok := mkvplan_element(data, child_at)
				if !inner_ok || inner_size == nil {
					return Mux_Error.Bad_Ebml_Size
				}
				if inner_id == BLOCK {
					if berr := mkvplan_patch_block(data, inner_body, from_byte, found_values); berr != nil {
						return berr
					}
				}
				next_at, next_ok := mkvplan_body_end(inner_body, inner_size.(u64))
				if !next_ok {
					return Mux_Error.Overflow
				}
				child_at = next_at
			}
		case:
		}
		at = end_value
	}
	return nil
}

// mkvplan_patch_block records body offset when the block at body
// carries track from (a one-byte vint here).
mkvplan_patch_block :: proc(data: []byte, body: int, from_byte: byte, found_values: ^[dynamic]int) -> Error {
	if body >= 0 && body < len(data) && data[body] == 0x80 | from_byte {
		return safe_append(found_values, body)
	}
	return nil
}