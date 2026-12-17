// Inputs (one file or several parts read as one stream), a bounds-checked
// big-endian slice reader, and box-building helpers. Phase 1 of the mux
// port: streams only, never a whole input file in memory.

package mux

import "base:runtime"
import "core:math/bits"
import "core:os"
import "core:strings"

// Mux_Error describes failures detected by this package itself. OS and
// allocator failures arrive as their own union members in Error.
Mux_Error :: enum {
	None,
	Truncated,
	Bad_Box_Size,
	Box_Overruns_Parent,
	Bad_Ebml_Id,
	Bad_Ebml_Size,
	Element_Overruns_Parent,
	Element_Overruns_Input,
	Bad_Sps,
	Bitstream_Ended,
	Bad_Exp_Golomb,
	Overflow,
	Does_Not_Fit,
	Bad_Descriptor,
	Bad_Sample_Entry,
	Unsupported,
	Unsupported_Channel_Config,
	No_Sps,
	No_Pps,
	Cancelled,
	Seek_Outside_Input,
	Changed_Size,
	No_Moov,
	Moof_Before_Moov,
	Box_Too_Large,
	Protected_Content,
	Bad_Sample_Table,
	Missing_Box,
	No_Program,
	Unsupported_Stream,
	No_Aac_Frames,
	Not_A_Ts_Track,
	No_Stream,
	Input_Changed,
	Not_Matroska,
}

// Error is the package error union.
Error :: union #shared_nil {
	Mux_Error,
	os.Error,
	runtime.Allocator_Error,
}

@(require_results)
safe_append :: proc(out: ^[dynamic]$E, value: E) -> Error {
	n, aerr := append(out, value)
	if aerr != nil {
		return aerr
	}
	if n != 1 {
		return Mux_Error.Does_Not_Fit
	}
	return nil
}

@(require_results)
safe_append_slice :: proc(out: ^[dynamic]$E, data: []E) -> Error {
	n, aerr := append(out, ..data)
	if aerr != nil {
		return aerr
	}
	if n != len(data) {
		return Mux_Error.Does_Not_Fit
	}
	return nil
}

checked_add_u64 :: proc "contextless" (a, b: u64) -> (sum: u64, ok: bool) {
	value, overflow := bits.overflowing_add(a, b)
	return value, !overflow
}

checked_mul_u64 :: proc "contextless" (a, b: u64) -> (product: u64, ok: bool) {
	value, overflow := bits.overflowing_mul(a, b)
	return value, !overflow
}

saturating_add_u64 :: proc "contextless" (a, b: u64) -> u64 {
	sum, overflow := bits.overflowing_add(a, b)
	if overflow {
		return max(u64)
	}
	return sum
}

saturating_add_i64 :: proc "contextless" (a, b: i64) -> i64 {
	sum, overflow := bits.overflowing_add(a, b)
	if overflow {
		if a >= 0 {
			return max(i64)
		}
		return min(i64)
	}
	return sum
}

saturating_sub_u64 :: proc "contextless" (a, b: u64) -> u64 {
	if b >= a {
		return 0
	}
	return a - b
}

saturating_sub_i64 :: proc "contextless" (a, b: i64) -> i64 {
	diff, overflow := bits.overflowing_sub(a, b)
	if overflow {
		if a >= 0 {
			return max(i64)
		}
		return min(i64)
	}
	return diff
}

index_from_u64 :: proc "contextless" (value: u64) -> (index: int, err: Error) {
	if value > u64(max(int)) {
		return 0, Mux_Error.Does_Not_Fit
	}
	return int(value), nil
}

fit_u16 :: proc "contextless" (value: u64) -> (fitted: u16, err: Error) {
	if value > u64(max(u16)) {
		return 0, Mux_Error.Does_Not_Fit
	}
	return u16(value), nil
}

fit_u32_from_u64 :: proc "contextless" (value: u64) -> (fitted: u32, err: Error) {
	if value > u64(max(u32)) {
		return 0, Mux_Error.Does_Not_Fit
	}
	return u32(value), nil
}

fit_u64_from_i64 :: proc "contextless" (value: i64) -> (fitted: u64, err: Error) {
	if value < 0 {
		return 0, Mux_Error.Does_Not_Fit
	}
	return u64(value), nil
}

fit_u32_from_i64 :: proc "contextless" (value: i64) -> (fitted: u32, err: Error) {
	if value < 0 || value > i64(max(u32)) {
		return 0, Mux_Error.Does_Not_Fit
	}
	return u32(value), nil
}

strings_clone_view :: proc(text: string, allocator := context.allocator) -> (cloned: string, err: Error) {
	value, cerr := strings.clone(text, allocator)
	if cerr != nil {
		return "", cerr
	}
	return value, nil
}

bytes_equal :: proc "contextless" (a, b: []byte) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

bytes_equal_string :: proc "contextless" (data: []byte, text: string) -> bool {
	if len(data) != len(text) {
		return false
	}
	for i in 0 ..< len(data) {
		if data[i] != text[i] {
			return false
		}
	}
	return true
}

equal_fourcc :: proc "contextless" (kind: [4]byte, text: string) -> bool {
	values := kind
	return bytes_equal_string(values[:], text)
}

make_fourcc :: proc "contextless" (a, b, c, d: byte) -> [4]byte {
	return [4]byte{a, b, c, d}
}

append_zeros :: proc(out: ^[dynamic]byte, count: int) -> Error {
	if count < 0 {
		return Mux_Error.Does_Not_Fit
	}
	for _ in 0 ..< count {
		err := put_u8(out, 0)
		if err != nil {
			return err
		}
	}
	return nil
}

// Input is a media input: one file, or several files read back to back as
// one stream. The zero value is an empty input. Strings and the slice are
// owned by the Input; free them with input_free using the same allocator.
Input :: struct {
	parts: []string,
}

input_file :: proc(path: string, allocator := context.allocator) -> (input: Input, err: Error) {
	cloned, cerr := strings.clone(path, allocator)
	if cerr != nil {
		return {}, cerr
	}
	parts, perr := make([]string, 1, allocator)
	if perr != nil {
		if len(cloned) > 0 {
			delete(cloned, allocator)
		}
		return {}, perr
	}
	parts[0] = cloned
	return Input{parts = parts}, nil
}

input_concat :: proc(paths: []string, allocator := context.allocator) -> (input: Input, err: Error) {
	parts, perr := make([]string, len(paths), allocator)
	if perr != nil {
		return {}, perr
	}
	cloned_count := 0
	for path, i in paths {
		cloned, cerr := strings.clone(path, allocator)
		if cerr != nil {
			for j in 0 ..< cloned_count {
				if len(parts[j]) > 0 {
					delete(parts[j], allocator)
				}
			}
			delete(parts, allocator)
			return {}, cerr
		}
		parts[i] = cloned
		cloned_count += 1
	}
	return Input{parts = parts}, nil
}

input_free :: proc(input: Input, allocator := context.allocator) {
	for part in input.parts {
		if len(part) > 0 {
			delete(part, allocator)
		}
	}
	if len(input.parts) > 0 {
		delete(input.parts, allocator)
	}
}

part_file_size :: proc(path: string) -> (size: u64, err: Error) {
	file, oerr := os.open(path)
	if oerr != nil {
		return 0, oerr
	}
	raw_size, serr := os.file_size(file)
	cerr := os.close(file)
	if serr != nil {
		return 0, serr
	}
	if cerr != nil {
		return 0, cerr
	}
	if raw_size < 0 {
		return 0, Mux_Error.Overflow
	}
	return u64(raw_size), nil
}

input_len :: proc(input: Input) -> (total: u64, err: Error) {
	total = 0
	for path in input.parts {
		size, serr := part_file_size(path)
		if serr != nil {
			return 0, serr
		}
		next, ok := checked_add_u64(total, size)
		if !ok {
			return 0, Mux_Error.Overflow
		}
		total = next
	}
	return total, nil
}

input_is_empty :: proc(input: Input) -> (empty: bool, err: Error) {
	total, lerr := input_len(input)
	if lerr != nil {
		return false, lerr
	}
	return total == 0, nil
}

write_u64_decimal :: proc(dst: []byte, value: u64) -> int {
	if len(dst) == 0 {
		return 0
	}
	reversed: [20]byte
	count := 0
	v := value
	if v == 0 {
		reversed[count] = '0'
		count += 1
	}
	for v > 0 {
		reversed[count] = byte('0' + int(v % 10))
		count += 1
		v /= 10
	}
	written := min(count, len(dst))
	for i in 0 ..< written {
		dst[i] = reversed[count - 1 - i]
	}
	return written
}

u64_decimal_len :: proc(value: u64) -> int {
	count := 1
	v := value
	for v >= 10 {
		v /= 10
		count += 1
	}
	return count
}

input_name :: proc(input: Input, allocator := context.allocator) -> (name: string, err: Error) {
	if len(input.parts) == 0 {
		cloned, cerr := strings.clone("<empty>", allocator)
		if cerr != nil {
			return "", cerr
		}
		return cloned, nil
	}
	if len(input.parts) == 1 {
		cloned, cerr := strings.clone(input.parts[0], allocator)
		if cerr != nil {
			return "", cerr
		}
		return cloned, nil
	}
	suffix_digits := u64_decimal_len(u64(len(input.parts) - 1))
	total := len(input.parts[0]) + len(" (+") + suffix_digits + len(" parts)")
	buf, berr := make([]byte, total, allocator)
	if berr != nil {
		return "", berr
	}
	pos := copy(buf, input.parts[0])
	pos += copy(buf[pos:], " (+")
	pos += write_u64_decimal(buf[pos:], u64(len(input.parts) - 1))
	pos += copy(buf[pos:], " parts)")
	return string(buf[:pos]), nil
}

// Concat_Part is one file of a Concat_Reader with its packed offset.
Concat_Part :: struct {
	path:  string,
	start: u64,
	len:   u64,
}

// Concat_Reader reads several files as one stream. Reads use os.read_at
// into the caller's bounded buffer; the open file is cached between reads
// but has no position state, so seeks are just a position change.
Concat_Reader :: struct {
	parts:      []Concat_Part,
	total:      u64,
	pos:        u64,
	open_file:  ^os.File,
	open_index: int,
	has_open:   bool,
	allocator:  runtime.Allocator,
}

concat_reader_open :: proc(input: Input, allocator := context.allocator) -> (reader: Concat_Reader, err: Error) {
	parts, perr := make([]Concat_Part, len(input.parts), allocator)
	if perr != nil {
		return {}, perr
	}
	start: u64 = 0
	for path, i in input.parts {
		size, serr := part_file_size(path)
		if serr != nil {
			if len(parts) > 0 {
				delete(parts, allocator)
			}
			return {}, serr
		}
		parts[i] = Concat_Part{path = path, start = start, len = size}
		next, ok := checked_add_u64(start, size)
		if !ok {
			if len(parts) > 0 {
				delete(parts, allocator)
			}
			return {}, Mux_Error.Overflow
		}
		start = next
	}
	return Concat_Reader{
		parts = parts,
		total = start,
		open_index = -1,
		allocator = allocator,
	}, nil
}

concat_reader_close :: proc(reader: ^Concat_Reader) {
	if reader.open_file != nil {
		_ = os.close(reader.open_file)
		reader.open_file = nil
	}
	if len(reader.parts) > 0 {
		delete(reader.parts, reader.allocator)
	}
	reader.parts = nil
	reader.total = 0
	reader.pos = 0
	reader.open_index = -1
	reader.has_open = false
}

concat_part_at :: proc(reader: ^Concat_Reader, pos: u64) -> (index: int, ok: bool) {
	if len(reader.parts) == 0 {
		return 0, false
	}
	lo := 0
	hi := len(reader.parts)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if reader.parts[mid].start <= pos {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo == 0 {
		return 0, false
	}
	i := lo - 1
	for i < len(reader.parts) {
		part := reader.parts[i]
		end, add_ok := checked_add_u64(part.start, part.len)
		if !add_ok {
			return 0, false
		}
		if pos < end {
			break
		}
		i += 1
	}
	if i >= len(reader.parts) {
		return 0, false
	}
	return i, true
}

concat_reader_read :: proc(reader: ^Concat_Reader, buf: []byte) -> (n: int, err: Error) {
	if len(buf) == 0 || reader.pos >= reader.total {
		return 0, nil
	}
	index, found := concat_part_at(reader, reader.pos)
	if !found {
		return 0, nil
	}
	part := reader.parts[index]
	offset := reader.pos - part.start
	left := part.len - offset
	want := len(buf)
	if left < u64(want) {
		want = int(left)
	}
	if offset > u64(max(i64)) {
		return 0, Mux_Error.Overflow
	}
	if !reader.has_open || reader.open_index != index {
		if reader.open_file != nil {
			_ = os.close(reader.open_file)
			reader.open_file = nil
		}
		file, oerr := os.open(part.path)
		if oerr != nil {
			return 0, oerr
		}
		reader.open_file = file
		reader.open_index = index
		reader.has_open = true
	}
	total_read := 0
	for total_read < want {
		chunk, rerr := os.read_at(reader.open_file, buf[total_read:want], i64(offset) + i64(total_read))
		if chunk > 0 {
			total_read += chunk
		}
		if rerr != nil {
			if total_read > 0 {
				break
			}
			return 0, Mux_Error.Changed_Size
		}
		if chunk == 0 {
			break
		}
	}
	if total_read == 0 {
		return 0, Mux_Error.Changed_Size
	}
	reader.pos = saturating_add_u64(reader.pos, u64(total_read))
	return total_read, nil
}

concat_reader_read_exact :: proc(reader: ^Concat_Reader, buf: []byte) -> Error {
	remaining := buf
	for len(remaining) > 0 {
		n, rerr := concat_reader_read(reader, remaining)
		if rerr != nil {
			return rerr
		}
		if n == 0 {
			return Mux_Error.Truncated
		}
		remaining = remaining[n:]
	}
	return nil
}

concat_reader_seek :: proc(reader: ^Concat_Reader, to: u64) -> Error {
	reader.pos = to
	return nil
}

// seek_to moves reader to an absolute target, validating that the delta
// fits an i64 like the Rust helper. current must track the reader pos.
concat_reader_seek_to :: proc(reader: ^Concat_Reader, current: ^u64, target: u64) -> Error {
	if target == current^ {
		return nil
	}
	if target > current^ {
		if target - current^ > u64(max(i64)) {
			return Mux_Error.Seek_Outside_Input
		}
	} else {
		if current^ - target > u64(max(i64)) + 1 {
			return Mux_Error.Seek_Outside_Input
		}
	}
	err := concat_reader_seek(reader, target)
	if err != nil {
		return err
	}
	current^ = target
	return nil
}

