// MPEG-TS to MP4 while a stream downloads: segments are fed in order
// as they arrive, each one's frames go straight into the output mdat
// (its video, then its audio), and the end only writes the moov. The
// stream is written once instead of segment parts first and the whole
// MP4 again after the download.
//
// After every segment a checkpoint (ts_checkpoint.odin) and a journal
// of written frames are saved next to the output, so a stopped
// download resumes where the conversion stood. A converter that
// cannot resume its checkpoint starts over and says so in the
// returned warnings (Converter_Restarted) instead of logging.

package mux

import "base:runtime"
import "core:os"

// TS_STREAM_DATA_START: media data starts after ftyp + 16-byte mdat header.
TS_STREAM_DATA_START :: MP4_FTYP_LEN + 16

Ts_Vframe_At :: struct {
	frame: Ts_Video_Frame,
	at:    int,
}

Ts_Aframe_At :: struct {
	time:     Maybe(i64),
	duration: u32,
	size:     int,
	at:       int,
}

// Ts_Stream_Batch holds one segment's frames before they are written.
Ts_Stream_Batch :: struct {
	video:   [dynamic]byte,
	audio:   [dynamic]byte,
	vframes: [dynamic]Ts_Vframe_At,
	aframes: [dynamic]Ts_Aframe_At,
}

ts_stream_batch_new :: proc(allocator := context.allocator) -> (batch: Ts_Stream_Batch, err: Error) {
	video_value, e1 := make([dynamic]byte, 0, 8192, allocator)
	if e1 != nil {
		return {}, e1
	}
	audio_value, e2 := make([dynamic]byte, 0, 8192, allocator)
	if e2 != nil {
		delete(video_value)
		return {}, e2
	}
	vframes_value, e3 := make([dynamic]Ts_Vframe_At, 0, 8, allocator)
	if e3 != nil {
		delete(video_value)
		delete(audio_value)
		return {}, e3
	}
	aframes_value, e4 := make([dynamic]Ts_Aframe_At, 0, 8, allocator)
	if e4 != nil {
		delete(video_value)
		delete(audio_value)
		delete(vframes_value)
		return {}, e4
	}
	return Ts_Stream_Batch{
		video = video_value,
		audio = audio_value,
		vframes = vframes_value,
		aframes = aframes_value,
	}, nil
}

ts_stream_batch_free :: proc(batch: ^Ts_Stream_Batch) {
	destroy_dynamic(&batch.video)
	destroy_dynamic(&batch.audio)
	destroy_dynamic(&batch.vframes)
	destroy_dynamic(&batch.aframes)
}

// Ts_To_Mp4 is a TS stream being converted to MP4 at path. It owns the
// output, journal, and checkpoint files plus all builder state; do
// not copy it after opening. Finish, discard, or close it exactly
// once (all are no-ops after the first).
Ts_To_Mp4 :: struct {
	path:         string,
	file:         ^os.File,
	journal:      ^os.File,
	saved:        ^os.File,
	state:        Ts_Stream_State,
	video_table:  Ts_Table_Builder,
	audio_table:  Ts_Table_Builder,
	released:     bool,
	allocator:    runtime.Allocator,
}

ts_with_extension :: proc(path: string, extension: string, allocator := context.allocator) -> (renamed: string, err: Error) {
	bytes_path := transmute([]byte)path
	dot_at := -1
	last_sep := -1
	for i in 0 ..< len(bytes_path) {
		if bytes_path[i] == '/' || bytes_path[i] == '\\' {
			last_sep = i
		}
		if bytes_path[i] == '.' && i > last_sep {
			dot_at = i
		}
	}
	prefix_len := len(bytes_path)
	if dot_at >= 0 {
		prefix_len = dot_at
	}
	total_len := prefix_len + 1 + len(extension)
	out_values, aerr := make([]byte, total_len, allocator)
	if aerr != nil {
		return "", aerr
	}
	copy(out_values, bytes_path[:prefix_len])
	out_values[prefix_len] = '.'
	copy(out_values[prefix_len + 1:], transmute([]byte)extension)
	return string(out_values), nil
}

ts_to_mp4_release :: proc(conv: ^Ts_To_Mp4) {
	if conv.released {
		return
	}
	conv.released = true
	if conv.file != nil {
		_ = os.close(conv.file)
		conv.file = nil
	}
	if conv.journal != nil {
		_ = os.close(conv.journal)
		conv.journal = nil
	}
	if conv.saved != nil {
		_ = os.close(conv.saved)
		conv.saved = nil
	}
	ts_stream_state_free(&conv.state)
	ts_table_builder_free(&conv.video_table)
	ts_table_builder_free(&conv.audio_table)
	if len(conv.path) > 0 {
		delete(conv.path, conv.allocator)
		conv.path = ""
	}
}

// ts_to_mp4_close abandons the conversion in memory only: the output,
// journal, and checkpoint files stay on disk for a later resume.
ts_to_mp4_close :: proc(conv: ^Ts_To_Mp4) {
	ts_to_mp4_release(conv)
}

ts_remove_aside :: proc(path: string) {
	err := os.remove(path)
	if err != nil && err != .Not_Exist {
		// Best effort, as in Rust (which logs): the conversion itself
		// is done or discarded either way.
	}
}

// ts_to_mp4_open creates the converter writing path. With resume, a
// saved conversion next to it goes on (a fresh one when there is
// none; a damaged one starts over with a Converter_Restarted warning
// instead of Rust's log line).
ts_to_mp4_open :: proc(path: string, resume: bool, allocator := context.allocator) -> (conv: Ts_To_Mp4, warnings: Mux_Warnings, err: Error) {
	if resume {
		reopened, found, rerr := ts_to_mp4_try_reopen(path, allocator)
		if rerr == nil && found {
			return reopened, warnings, nil
		}
		if rerr != nil {
			warnings_add(&warnings, Warning_Code.Converter_Restarted, 1)
		}
	}
	fresh_conv, ferr := ts_to_mp4_fresh(path, allocator)
	if ferr != nil {
		return {}, warnings, ferr
	}
	return fresh_conv, warnings, nil
}

ts_to_mp4_fresh :: proc(path: string, allocator := context.allocator) -> (conv: Ts_To_Mp4, err: Error) {
	conv.allocator = allocator
	path_clone, cerr := strings_clone_view(path, allocator)
	if cerr != nil {
		return {}, cerr
	}
	conv.path = path_clone
	defer {
		if err != nil {
			ts_to_mp4_release(&conv)
		}
	}
	file_value, ferr := os.create(path)
	if ferr != nil {
		err = ferr
		return {}, err
	}
	conv.file = file_value
	head_value, herr := make([dynamic]byte, 0, TS_STREAM_DATA_START, allocator)
	if herr != nil {
		err = herr
		return {}, err
	}
	defer destroy_dynamic(&head_value)
	if ferr2 := mp4_ftyp(&head_value); ferr2 != nil {
		err = ferr2
		return {}, err
	}
	if rerr := resize(&head_value, TS_STREAM_DATA_START); rerr != nil {
		err = rerr
		return {}, err
	}
	if werr := fmp4_write_at_exact(conv.file, head_value[:], 0); werr != nil {
		err = werr
		return {}, err
	}
	journal_path_value, jerr := ts_with_extension(path, "journal", allocator)
	if jerr != nil {
		err = jerr
		return {}, err
	}
	journal_file, jerr2 := os.create(journal_path_value)
	if len(journal_path_value) > 0 {
		delete(journal_path_value, allocator)
	}
	if jerr2 != nil {
		err = jerr2
		return {}, err
	}
	conv.journal = journal_file
	saved_path_value, serr := ts_with_extension(path, "ckpt", allocator)
	if serr != nil {
		err = serr
		return {}, err
	}
	saved_file, serr2 := os.create(saved_path_value)
	if len(saved_path_value) > 0 {
		delete(saved_path_value, allocator)
	}
	if serr2 != nil {
		err = serr2
		return {}, err
	}
	conv.saved = saved_file
	state_value, sterr := ts_stream_state_new(allocator)
	if sterr != nil {
		err = sterr
		return {}, err
	}
	conv.state = state_value
	conv.state.end = TS_STREAM_DATA_START
	video_table_value, vterr := ts_table_builder_new(TS_MAX_GAP, 3000, allocator)
	if vterr != nil {
		err = vterr
		return {}, err
	}
	conv.video_table = video_table_value
	audio_table_value, aterr := ts_table_builder_new(TS_MAX_GAP, 1024, allocator)
	if aterr != nil {
		err = aterr
		return {}, err
	}
	conv.audio_table = audio_table_value
	if cerr2 := ts_to_mp4_checkpoint(&conv); cerr2 != nil {
		err = cerr2
		return {}, err
	}
	return conv, nil
}

ts_ckpt_checked :: proc(saved: []byte) -> (inner: []byte, ok: bool) {
	if len(saved) < 4 {
		return nil, false
	}
	prefix_len := be_u32_at(saved, 0)
	total_needed := u64(prefix_len) + 8
	if u64(len(saved)) != total_needed {
		return nil, false
	}
	tail_at := int(prefix_len) + 4
	if tail_at + 4 > len(saved) {
		return nil, false
	}
	suffix_len := be_u32_at(saved, tail_at)
	if suffix_len != prefix_len {
		return nil, false
	}
	return saved[4:4 + int(prefix_len)], true
}

ts_to_mp4_try_reopen :: proc(path: string, allocator := context.allocator) -> (conv: Ts_To_Mp4, found: bool, err: Error) {
	saved_path_value, serr := ts_with_extension(path, "ckpt", allocator)
	if serr != nil {
		return {}, false, serr
	}
	saved_file, serr2 := os.open(saved_path_value)
	if len(saved_path_value) > 0 {
		delete(saved_path_value, allocator)
	}
	if serr2 != nil {
		// No readable checkpoint: fresh silently, as in Rust.
		return {}, false, nil
	}
	saved_len_raw, lerr := os.file_size(saved_file)
	if lerr != nil || saved_len_raw < 0 {
		_ = os.close(saved_file)
		return {}, false, nil
	}
	saved_len, ierr := index_from_u64(u64(saved_len_raw))
	if ierr != nil {
		_ = os.close(saved_file)
		return {}, false, nil
	}
	saved_bytes, berr := make([]byte, saved_len, allocator)
	if berr != nil {
		_ = os.close(saved_file)
		return {}, false, berr
	}
	read_err := fmp4_read_at_exact(saved_file, saved_bytes, 0)
	_ = os.close(saved_file)
	if read_err != nil {
		delete(saved_bytes, allocator)
		return {}, false, nil
	}
	inner_value, checked_ok := ts_ckpt_checked(saved_bytes)
	if !checked_ok {
		delete(saved_bytes, allocator)
		return {}, false, Mux_Error.Truncated
	}
	state_value, lerr2 := ts_stream_state_load(inner_value, allocator)
	delete(saved_bytes, allocator)
	if lerr2 != nil {
		return {}, false, lerr2
	}
	conv.allocator = allocator
	conv.state = state_value
	defer {
		if err != nil {
			ts_to_mp4_release(&conv)
		}
	}
	path_clone, cerr := strings_clone_view(path, allocator)
	if cerr != nil {
		err = cerr
		return {}, false, err
	}
	conv.path = path_clone
	file_value, ferr := os.open(path, {.Read, .Write})
	if ferr != nil {
		err = ferr
		return {}, false, err
	}
	conv.file = file_value
	file_len_raw, ferr2 := os.file_size(file_value)
	if ferr2 != nil {
		err = ferr2
		return {}, false, err
	}
	if file_len_raw < 0 || u64(file_len_raw) < conv.state.end {
		err = Mux_Error.Truncated
		return {}, false, err
	}
	if conv.state.end > u64(max(i64)) {
		err = Mux_Error.Overflow
		return {}, false, err
	}
	if terr := os.truncate(file_value, i64(conv.state.end)); terr != nil {
		err = terr
		return {}, false, err
	}
	journal_path_value, jerr := ts_with_extension(path, "journal", allocator)
	if jerr != nil {
		err = jerr
		return {}, false, err
	}
	journal_file, jerr2 := os.open(journal_path_value, {.Read, .Write})
	if len(journal_path_value) > 0 {
		delete(journal_path_value, allocator)
	}
	if jerr2 != nil {
		err = jerr2
		return {}, false, err
	}
	conv.journal = journal_file
	if conv.state.journal > u64(max(i64)) {
		err = Mux_Error.Overflow
		return {}, false, err
	}
	if terr := os.truncate(journal_file, i64(conv.state.journal)); terr != nil {
		err = terr
		return {}, false, err
	}
	saved_path_value2, serr3 := ts_with_extension(path, "ckpt", allocator)
	if serr3 != nil {
		err = serr3
		return {}, false, err
	}
	saved_out_file, serr4 := os.open(saved_path_value2, {.Write})
	if len(saved_path_value2) > 0 {
		delete(saved_path_value2, allocator)
	}
	if serr4 != nil {
		err = serr4
		return {}, false, err
	}
	conv.saved = saved_out_file
	video_table_value, vterr := ts_table_builder_new(TS_MAX_GAP, 3000, allocator)
	if vterr != nil {
		err = vterr
		return {}, false, err
	}
	conv.video_table = video_table_value
	audio_table_value, aterr := ts_table_builder_new(TS_MAX_GAP, 1024, allocator)
	if aterr != nil {
		err = aterr
		return {}, false, err
	}
	conv.audio_table = audio_table_value
	journal_offset: u64 = 0
	for journal_offset < conv.state.journal {
		rec_value, rec_has, rerr := ts_rec_read_one(journal_file, &journal_offset, conv.state.journal)
		if rerr != nil {
			err = rerr
			return {}, false, err
		}
		if !rec_has {
			break
		}
		if terr2 := ts_to_mp4_table(&conv, &rec_value); terr2 != nil {
			err = terr2
			return {}, false, err
		}
	}
	return conv, true, nil
}

// ts_to_mp4_next_segment is the count of segments fed so far.
ts_to_mp4_next_segment :: proc(conv: ^Ts_To_Mp4) -> int {
	if conv.state.next > u64(max(int)) {
		return max(int)
	}
	return int(conv.state.next)
}

// ts_to_mp4_path returns the output path (borrowed).
ts_to_mp4_path :: proc(conv: ^Ts_To_Mp4) -> string {
	return conv.path
}

ts_to_mp4_checkpoint :: proc(conv: ^Ts_To_Mp4) -> Error {
	data_value, serr := ts_stream_state_save(&conv.state, conv.allocator)
	if serr != nil {
		return serr
	}
	defer destroy_dynamic(&data_value)
	len32, ferr := fit_u32_from_u64(u64(len(data_value)))
	if ferr != nil {
		return ferr
	}
	all_value, aerr := make([dynamic]byte, 0, len(data_value) + 8, conv.allocator)
	if aerr != nil {
		return aerr
	}
	defer destroy_dynamic(&all_value)
	if err := put_u32_be(&all_value, len32); err != nil {
		return err
	}
	if err := safe_append_slice(&all_value, data_value[:]); err != nil {
		return err
	}
	if err := put_u32_be(&all_value, len32); err != nil {
		return err
	}
	if werr := fmp4_write_at_exact(conv.saved, all_value[:], 0); werr != nil {
		return werr
	}
	if u64(len(all_value)) > u64(max(i64)) {
		return Mux_Error.Overflow
	}
	return os.truncate(conv.saved, i64(len(all_value)))
}

