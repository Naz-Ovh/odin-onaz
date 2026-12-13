// Memory-audit sweeps (T4): hostile truncations and single-byte
// mutations of the fixtures must never panic, read/write out of
// bounds, or leak (the tracking allocator reports leaks). Any
// parse result (ok or error) is acceptable; a crash is not.

package mux

import "core:os"
import "core:testing"

@(test)
test_memaudit_ebml_sweep :: proc(t: ^testing.T) {
	data := test_fixture_bytes(t, "video.webm", context.allocator)
	if cap(data) == 0 {
		return
	}
	defer delete(data)
	for n in 0 ..= len(data) {
		elements, err := ebml_children(data[:n], context.allocator)
		if err == nil {
			delete(elements)
		}
		reader := buf_new(data[:n])
		boxes, berr := buf_boxes(&reader, context.allocator)
		if berr == nil {
			delete(boxes)
		}
	}
	for i in 0 ..< len(data) {
		mutated, merr := make([dynamic]byte, 0, len(data), context.allocator)
		testing.expect(t, merr == nil, "mutant alloc failed")
		if merr != nil {
			return
		}
		expect_write_ok(t, safe_append_slice(&mutated, data[:]))
		mutated[i] ~= 0xff
		elements, err := ebml_children(mutated[:], context.allocator)
		if err == nil {
			delete(elements)
		}
		reader := buf_new(mutated[:])
		boxes, berr := buf_boxes(&reader, context.allocator)
		if berr == nil {
			delete(boxes)
		}
		delete(mutated)
	}
}

@(test)
test_memaudit_subs_sweep :: proc(t: ^testing.T) {
	data := test_fixture_bytes(t, "sample.vtt", context.allocator)
	if cap(data) == 0 {
		return
	}
	defer delete(data)
	for n in 0 ..= len(data) {
		subtitle, err := subs_parse(string(data[:n]), context.allocator)
		if err == nil {
			subs_free_subtitle(&subtitle, context.allocator)
		}
	}
	for i in 0 ..< len(data) {
		mutated, merr := make([dynamic]byte, 0, len(data), context.allocator)
		testing.expect(t, merr == nil, "mutant alloc failed")
		if merr != nil {
			return
		}
		expect_write_ok(t, safe_append_slice(&mutated, data[:]))
		mutated[i] ~= 0xff
		subtitle, err := subs_parse(string(mutated[:]), context.allocator)
		if err == nil {
			subs_free_subtitle(&subtitle, context.allocator)
		}
		delete(mutated)
	}
}

@(test)
test_memaudit_pes_sweep :: proc(t: ^testing.T) {
	data := test_fixture_bytes(t, "stream0.ts", context.allocator)
	if cap(data) == 0 {
		return
	}
	defer delete(data)
	limit := min(len(data), 4096)
	for n in 0 ..= limit {
		pes, ok, err := ts_parse_pes(data[:n], context.allocator)
		if ok && err == nil {
			destroy_pes(&pes, context.allocator)
		}
		if _, serr := parse_sps(data[:n], context.allocator); serr != nil {
			// parse_sps frees its unescape buffer on every path.
		}
	}
}

@(test)
test_memaudit_mp4_truncation_sweep :: proc(t: ^testing.T) {
	data := test_fixture_bytes(t, "video.mp4", context.allocator)
	if cap(data) == 0 {
		return
	}
	defer delete(data)
	dir, dir_ok := test_temp_dir(t, "fdm-mux-memaudit-")
	if !dir_ok {
		return
	}
	defer _ = os.remove_all(dir)
	defer if len(dir) > 0 {
		delete(dir, context.allocator)
	}
	path := test_join_path(t, dir, "trunc.mp4")
	defer if len(path) > 0 {
		delete(path, context.allocator)
	}
	for n := 0; n <= len(data); n += 17 {
		testing.expect(t, test_write_file(t, path, data[:n]), "write trunc failed")
		input, ierr := input_file(path, context.allocator)
		if ierr != nil {
			continue
		}
		tracks, _, rerr := mp4_read(input, 0, context.allocator)
		input_free(input, context.allocator)
		if rerr == nil {
			free_tracks(tracks, context.allocator)
		}
	}
}

@(test)
test_memaudit_mkv_truncation_sweep :: proc(t: ^testing.T) {
	data := test_fixture_bytes(t, "audio.webm", context.allocator)
	if cap(data) == 0 {
		return
	}
	defer delete(data)
	dir, dir_ok := test_temp_dir(t, "fdm-mux-memaudit-")
	if !dir_ok {
		return
	}
	defer _ = os.remove_all(dir)
	defer if len(dir) > 0 {
		delete(dir, context.allocator)
	}
	path := test_join_path(t, dir, "trunc.webm")
	defer if len(path) > 0 {
		delete(path, context.allocator)
	}
	want := [3]Kind{Kind.Video, Kind.Audio, Kind.Subtitle}
	for n := 0; n <= len(data); n += 37 {
		testing.expect(t, test_write_file(t, path, data[:n]), "write trunc failed")
		input, ierr := input_file(path, context.allocator)
		if ierr != nil {
			continue
		}
		tracks, _, rerr := mkv_read(input, 0, want[:], context.allocator)
		input_free(input, context.allocator)
		if rerr == nil {
			free_mkv_tracks(tracks, context.allocator)
		}
	}
}
