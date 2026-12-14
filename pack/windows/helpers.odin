// MSI naming, 8.3 short-name generation, deterministic SHA-1 v5 GUIDs,
// civil/FILETIME conversion, and 1x1 white banner BMP helper.
package pack_windows

import "core:encoding/endian"
import "core:fmt"
import "core:strings"
import pack "onaz:pack/core"

// msi_identifier formats a readable MSI identifier (max 72 chars, [A-Za-z0-9_.]).
@(require_results)
msi_identifier :: proc(prefix: string, n: int, path: string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	fmt.sbprintf(&b, "%s%d_", prefix, n)
	for i in 0 ..< len(path) {
		c := path[i]
		ok := (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '.'
		strings.write_byte(&b, c if ok else '_')
	}
	s := strings.to_string(b)
	if len(s) > 72 {
		return s[:72]
	}
	return s
}

// msi_short_name returns `SHORT~1.EXT|long name` (or plain name when already 8.3 and unused).
@(require_results)
msi_short_name :: proc(long_name: string, used: ^map[string]bool, allocator := context.temp_allocator) -> string {
	stem := long_name
	ext := ""
	has_ext := false
	if dot := strings.last_index_byte(long_name, '.'); dot > 0 {
		stem = long_name[:dot]
		ext = long_name[dot + 1:]
		has_ext = true
	}
	legal :: proc(s: string) -> bool {
		for i in 0 ..< len(s) {
			c := s[i]
			ok := (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
				strings.index_byte("_-!#$%&'()@^`{}~", c) >= 0
			if !ok {
				return false
			}
		}
		return true
	}
	is_83 := len(stem) > 0 && len(stem) <= 8 && legal(stem) && strings.index_byte(stem, '.') < 0 &&
		(!has_ext || (len(ext) <= 3 && legal(ext)))
	if is_83 {
		up := ascii_upper(long_name, context.temp_allocator)
		if up not_in used^ {
			used^[up] = true
			res, _ := strings.clone(long_name, allocator)
			return res
		}
	}

	squash_ext := ""
	if has_ext {
		squash_ext = squash_alnum_upper(ext, 3, context.temp_allocator)
	}
	for n := 1; n < 99999; n += 1 {
		tail := fmt.tprintf("~%d", n)
		base := squash_alnum_upper(stem, max(1, 8 - len(tail)), context.temp_allocator)
		if len(base) == 0 {
			base = "F"
		}
		short := fmt.tprintf("%s%s.%s", base, tail, squash_ext) if len(squash_ext) > 0 else fmt.tprintf("%s%s", base, tail)
		if short not_in used^ {
			owned_key, _ := strings.clone(short, context.temp_allocator)
			used^[owned_key] = true
			return fmt.aprintf("%s|%s", short, long_name, allocator = allocator)
		}
	}
	return long_name
}

@(private = "file")
ascii_upper :: proc(s: string, allocator := context.temp_allocator) -> string {
	b := make([]u8, len(s), allocator)
	for i in 0 ..< len(s) {
		c := s[i]
		b[i] = c - 32 if (c >= 'a' && c <= 'z') else c
	}
	return string(b)
}

@(private = "file")
squash_alnum_upper :: proc(s: string, max_len: int, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	for i in 0 ..< len(s) {
		c := s[i]
		if (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') {
			strings.write_byte(&b, c)
		} else if c >= 'a' && c <= 'z' {
			strings.write_byte(&b, c - 32)
		}
		if strings.builder_len(b) >= max_len {
			break
		}
	}
	return strings.to_string(b)
}

// msi_guid returns a braced uppercase deterministic v5-style GUID derived from upgrade_code and seed.
@(require_results)
msi_guid :: proc(upgrade_code, seed: string, allocator := context.temp_allocator) -> string {
	inp := fmt.tprintf("%s %s", upgrade_code, seed)
	digest := pack.sha1_bytes(transmute([]u8)inp)
	b: [16]u8
	copy(b[:], digest[:16])
	b[6] = (b[6] & 0x0F) | 0x50
	b[8] = (b[8] & 0x3F) | 0x80
	hex_digits := "0123456789ABCDEF"
	out := make([]u8, 38, allocator)
	out[0] = '{'
	out[37] = '}'
	pos := 1
	for i in 0 ..< 16 {
		if i == 4 || i == 6 || i == 8 || i == 10 {
			out[pos] = '-'
			pos += 1
		}
		out[pos] = hex_digits[b[i] >> 4]
		out[pos + 1] = hex_digits[b[i] & 0x0F]
		pos += 2
	}
	return string(out)
}

// msi_white_bitmap builds a 1x1 24-bit white BMP stretched across the top banner of built-in dialogs.
@(require_results)
msi_white_bitmap :: proc(allocator := context.temp_allocator) -> []u8 {
	bmp := make([]u8, 58, allocator)
	bmp[0] = 'B'
	bmp[1] = 'M'
	endian.put_u32(bmp[2:6], .Little, 58)
	endian.put_u32(bmp[10:14], .Little, 54)
	endian.put_u32(bmp[14:18], .Little, 40)
	endian.put_i32(bmp[18:22], .Little, 1)
	endian.put_i32(bmp[22:26], .Little, 1)
	endian.put_u16(bmp[26:28], .Little, 1)
	endian.put_u16(bmp[28:30], .Little, 24)
	endian.put_u32(bmp[34:38], .Little, 4)
	bmp[54] = 0xFF
	bmp[55] = 0xFF
	bmp[56] = 0xFF
	return bmp
}

// unix_to_filetime converts Unix epoch seconds to Windows FILETIME (100ns ticks since 1601-01-01).
@(require_results)
unix_to_filetime :: proc(unix_secs: u64) -> u64 {
	EPOCH_DIFF :: u64(11_644_473_600)
	return (unix_secs + EPOCH_DIFF) * 10_000_000
}

// unix_to_civil converts Unix seconds into UTC (year, month, day, hour, minute).
@(require_results)
unix_to_civil :: proc(unix_secs: u64) -> (year, month, day, hour, minute: u16) {
	secs_day := unix_secs % 86400
	hour = u16(secs_day / 3600)
	minute = u16((secs_day % 3600) / 60)

	days := i64(unix_secs / 86400) + 719468
	era := (days if days >= 0 else days - 146096) / 146097
	doe := days - era * 146097
	yoe := (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
	y := yoe + era * 400
	doy := doe - (365 * yoe + yoe / 4 - yoe / 100)
	mp := (5 * doy + 2) / 153
	d := doy - (153 * mp + 2) / 5 + 1
	m := mp + (3 if mp < 10 else -9)
	if m <= 2 {
		y += 1
	}
	return u16(y), u16(m), u16(d), hour, minute
}
