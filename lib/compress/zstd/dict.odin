package zstd

DICT_MAGIC :: 0xEC30A437

// decoder_set_dict installs a raw or formatted dictionary for later frames.
@(require_results)
decoder_set_dict :: proc(d: ^Decoder, dict: []u8) -> Error {
	if d == nil {
		return .Invalid_Argument
	}
	if len(dict) == 0 {
		clear_dictionary(d)
		return .None
	}
	if len(dict) < 8 {
		return .Invalid_Dictionary
	}

	alloc := decoder_allocator(d)
	temp_huf: HUF_Table
	temp_ll: FSE_Table
	temp_of: FSE_Table
	temp_ml: FSE_Table
	rep: [3]u64 = {1, 4, 8}
	dict_id: u32
	formatted := false
	content_slice: []u8
	pos := 0

	magic := load_u32le(dict, 0)
	if magic == DICT_MAGIC {
		dict_id = load_u32le(dict, 4)
		if dict_id == 0 {
			return .Invalid_Dictionary
		}
		pos = 8

		tsize, herr := huf_read_table(&temp_huf, dict[pos:])
		if herr != .None || tsize <= 0 || tsize > len(dict) - pos {
			return .Invalid_Dictionary
		}
		pos += tsize

		of_consumed, of_err := fse_read_table_description(&temp_of, dict[pos:], 31, 8)
		if of_err != .None || of_consumed <= 0 || of_consumed > len(dict) - pos {
			return .Invalid_Dictionary
		}
		pos += of_consumed

		ml_consumed, ml_err := fse_read_table_description(&temp_ml, dict[pos:], 52, 9)
		if ml_err != .None || ml_consumed <= 0 || ml_consumed > len(dict) - pos {
			return .Invalid_Dictionary
		}
		pos += ml_consumed

		ll_consumed, ll_err := fse_read_table_description(&temp_ll, dict[pos:], 35, 9)
		if ll_err != .None || ll_consumed <= 0 || ll_consumed > len(dict) - pos {
			return .Invalid_Dictionary
		}
		pos += ll_consumed

		if len(dict) - pos < 12 {
			return .Invalid_Dictionary
		}
		rep[0] = u64(load_u32le(dict, pos))
		rep[1] = u64(load_u32le(dict, pos + 4))
		rep[2] = u64(load_u32le(dict, pos + 8))
		pos += 12

		content_slice = dict[pos:]
		if len(content_slice) == 0 {
			return .Invalid_Dictionary
		}
		for i in 0..<3 {
			if rep[i] == 0 || rep[i] > u64(len(content_slice)) {
				return .Invalid_Dictionary
			}
		}
		formatted = true
	} else {
		content_slice = dict
	}

	copy_buf, aerr := make([]u8, len(content_slice), alloc)
	if aerr != nil {
		return .Out_Of_Memory
	}
	copy(copy_buf, content_slice)

	if len(d.dict_content) > 0 {
		delete(d.dict_content, alloc)
	}
	d.dict_content = copy_buf
	d.dict_set = true
	d.dict_formatted = formatted
	d.dict_id = dict_id
	d.dict_rep = rep
	if formatted {
		d.dict_huf = temp_huf
		d.dict_ll = temp_ll
		d.dict_of = temp_of
		d.dict_ml = temp_ml
	}
	return .None
}

clear_dictionary :: proc(d: ^Decoder) {
	if len(d.dict_content) > 0 {
		alloc := d.allocator
		if alloc.procedure != nil {
			delete(d.dict_content, alloc)
		}
	}
	d.dict_content = nil
	d.dict_set = false
	d.dict_formatted = false
	d.dict_id = 0
	d.dict_rep = {1, 4, 8}
}

// apply_dictionary_frame checks the frame dictionary ID and resets frame tables.
@(require_results)
apply_dictionary_frame :: proc(d: ^Decoder, frame_dict_id: u32) -> Error {
	if frame_dict_id != 0 {
		if !d.dict_set || !d.dict_formatted || d.dict_id != frame_dict_id {
			return .Dictionary_Mismatch
		}
	}
	if d.dict_set && d.dict_formatted {
		d.huf = d.dict_huf
		d.huf_valid = true
		d.ll = d.dict_ll
		d.ll_valid = true
		d.of = d.dict_of
		d.of_valid = true
		d.ml = d.dict_ml
		d.ml_valid = true
		d.rep = d.dict_rep
	} else {
		d.huf_valid = false
		d.ll_valid = false
		d.of_valid = false
		d.ml_valid = false
		d.rep = {1, 4, 8}
	}
	return .None
}
