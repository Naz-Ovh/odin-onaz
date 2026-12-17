package thumbnail

// Site-thumbnail data path for video downloads: derive a stable
// thumbnail URL from a page URL (YouTube today; see README for the
// sites that cannot be derived natively yet), the on-disk cache
// format (raw premultiplied pixels behind a tiny header, so the UI
// never decodes JPEG/PNG at paint time), and cache-path helpers.
// Fetching, decoding and crash-safe storage live in fetch.odin.
//
// The cache stores the decoded 96x64 Cover result (48x32 logical
// at display scale 2) as little-endian u32 premultiplied ARGB —
// the exact onaz:gfx/canvas layout. Measured size: 16-byte header
// + 96*64*4 = 24,592 bytes fixed per thumbnail. A PNG of the same
// tile would be smaller for photos but needs unpremultiply ->
// encode on write and decode on every paint; raw is lossless,
// fixed-size, and loads with one memcpy-equivalent copy.

import "core:mem"
import "core:strings"
import gfx_image "onaz:gfx/image"

// THUMB_WIDTH / THUMB_HEIGHT is the cached tile size: 48x32 logical
// pixels at display scale 2.
THUMB_WIDTH :: 96
THUMB_HEIGHT :: 64

// MAX_FETCH_BYTES caps one fetched thumbnail body (rejected above).
MAX_FETCH_BYTES :: 1_048_576

// HEADER_SIZE is magic(8) + width u32 LE + height u32 LE.
HEADER_SIZE :: 16

MAGIC :: "FDMTMB01"

// Error is the package error channel. Underlying http, image and
// os failures are mapped onto it so callers handle one enum.
Error :: enum {
	None,
	Bad_Url,
	Http,
	Http_Status,
	Too_Large,
	Decode_Failed,
	Unsupported_Format,
	Dimensions_Too_Large,
	Invalid_Dimensions,
	Corrupt_Cache,
	Not_Found,
	Io,
	Out_Of_Memory,
}

map_decode_error :: proc(err: gfx_image.Decode_Error) -> Error {
	switch err {
	case .None:
		return .None
	case .Empty_Input, .Decode_Failed:
		return .Decode_Failed
	case .Unsupported_Format, .Unsupported_Image:
		return .Unsupported_Format
	case .Dimensions_Too_Large:
		return .Dimensions_Too_Large
	case .Invalid_Dimensions, .Invalid_Destination:
		return .Invalid_Dimensions
	case .Out_Of_Memory:
		return .Out_Of_Memory
	}
	return .Decode_Failed
}

is_video_id_char :: proc "contextless" (c: byte) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		(c >= '0' && c <= '9') || c == '_' || c == '-'
}

// valid_video_id mirrors the YouTube id shape FDM already accepts
// in onaz:download/detect/youtube (10-12 or 33 word/dash chars).
valid_video_id :: proc "contextless" (id: string) -> bool {
	if !(len(id) >= 10 && len(id) <= 12 || len(id) == 33) {
		return false
	}
	for i in 0 ..< len(id) {
		if !is_video_id_char(id[i]) {
			return false
		}
	}
	return true
}

host_of_url :: proc(url: string) -> string {
	rest := url
	if scheme := strings.index(rest, "://"); scheme >= 0 {
		rest = rest[scheme + 3:]
	}
	end := len(rest)
	for i in 0 ..< len(rest) {
		if rest[i] == '/' || rest[i] == '?' || rest[i] == '#' {
			end = i
			break
		}
	}
	authority := rest[:end]
	if at := strings.last_index_byte(authority, '@'); at >= 0 {
		authority = authority[at + 1:]
	}
	if strings.has_prefix(authority, "[") {
		if close_at := strings.index_byte(authority, ']'); close_at >= 0 {
			return authority[:close_at + 1]
		}
		return authority
	}
	if colon := strings.index_byte(authority, ':'); colon >= 0 {
		authority = authority[:colon]
	}
	return authority
}

host_matches_youtube :: proc(host: string) -> bool {
	h := strings.to_lower(host, context.temp_allocator)
	return h == "youtube.com" || strings.has_suffix(h, ".youtube.com") ||
		h == "youtube-nocookie.com" || strings.has_suffix(h, ".youtube-nocookie.com") ||
		h == "youtu.be" || h == "www.youtu.be"
}

path_of_url :: proc(url: string) -> string {
	rest := url
	if scheme := strings.index(rest, "://"); scheme >= 0 {
		rest = rest[scheme + 3:]
	}
	slash := strings.index_byte(rest, '/')
	if slash < 0 {
		return ""
	}
	path := rest[slash:]
	if frag := strings.index_byte(path, '#'); frag >= 0 {
		path = path[:frag]
	}
	if query := strings.index_byte(path, '?'); query >= 0 {
		path = path[:query]
	}
	return path
}

query_value :: proc(url: string, key: string) -> (string, bool) {
	qmark := strings.index_byte(url, '?')
	if qmark < 0 {
		return "", false
	}
	query := url[qmark + 1:]
	if frag := strings.index_byte(query, '#'); frag >= 0 {
		query = query[:frag]
	}
	for len(query) > 0 {
		pair := query
		if amp := strings.index_byte(query, '&'); amp >= 0 {
			pair = query[:amp]
			query = query[amp + 1:]
		} else {
			query = ""
		}
		if eq := strings.index_byte(pair, '='); eq >= 0 && pair[:eq] == key {
			return pair[eq + 1:], true
		}
	}
	return "", false
}

// youtube_video_id_from_url extracts a YouTube video id from
// watch?v=, /shorts/, /embed/, /live/ and youtu.be/<id> URLs.
// The result borrows url; ok is false for other hosts/shapes.
youtube_video_id_from_url :: proc(url: string) -> (id: string, ok: bool) {
	host := host_of_url(url)
	if !host_matches_youtube(host) {
		return "", false
	}
	path := path_of_url(url)
	lowered_host := strings.to_lower(host, context.temp_allocator)
	if lowered_host == "youtu.be" || lowered_host == "www.youtu.be" {
		if len(path) > 1 {
			candidate := path[1:]
			if slash := strings.index_byte(candidate, '/'); slash >= 0 {
				candidate = candidate[:slash]
			}
			if valid_video_id(candidate) {
				return candidate, true
			}
		}
		return "", false
	}
	if path == "/watch" {
		if value, found := query_value(url, "v"); found && valid_video_id(value) {
			return value, true
		}
		return "", false
	}
	prefixes := [3]string{"/shorts/", "/embed/", "/live/"}
	for i in 0 ..< 3 {
		prefix := prefixes[i]
		if strings.has_prefix(path, prefix) {
			candidate := path[len(prefix):]
			if slash := strings.index_byte(candidate, '/'); slash >= 0 {
				candidate = candidate[:slash]
			}
			if valid_video_id(candidate) {
				return candidate, true
			}
			return "", false
		}
	}
	if path == "/embed" || path == "/embed/" {
		if value, found := query_value(url, "docid"); found && valid_video_id(value) {
			return value, true
		}
	}
	return "", false
}

// youtube_thumbnail_url builds the stable hqdefault JPEG URL for a
// validated video id.
@(require_results)
youtube_thumbnail_url :: proc(video_id: string, allocator: mem.Allocator = context.allocator) -> (string, Error) {
	if !valid_video_id(video_id) {
		return "", .Bad_Url
	}
	out, err := strings.concatenate([]string{"https://i.ytimg.com/vi/", video_id, "/hqdefault.jpg"}, allocator)
	if err != nil {
		return "", .Out_Of_Memory
	}
	return out, .None
}

// derive_thumbnail_url returns the site thumbnail URL for a page
// URL, or "" (no error) when none can be derived natively. Today
// only YouTube derives (hqdefault.jpg); other sites need a poster
// the extension does not send yet (see README).
@(require_results)
derive_thumbnail_url :: proc(page_url: string, allocator: mem.Allocator = context.allocator) -> (string, Error) {
	id, ok := youtube_video_id_from_url(page_url)
	if !ok {
		return "", .None
	}
	return youtube_thumbnail_url(id, allocator)
}

write_u32_le :: proc(dst: []u8, offset: int, value: u32) {
	dst[offset] = u8(value)
	dst[offset + 1] = u8(value >> 8)
	dst[offset + 2] = u8(value >> 16)
	dst[offset + 3] = u8(value >> 24)
}

read_u32_le :: proc(src: []u8, offset: int) -> u32 {
	return u32(src[offset]) | u32(src[offset + 1]) << 8 | u32(src[offset + 2]) << 16 | u32(src[offset + 3]) << 24
}

// encode_image serializes a premultiplied canvas image into the
// cache format. The caller owns the result (delete with allocator).
@(require_results)
encode_image :: proc(img: gfx_image.Canvas_Image, allocator: mem.Allocator = context.allocator) -> ([]u8, Error) {
	if img.width <= 0 || img.height <= 0 {
		return nil, .Invalid_Dimensions
	}
	count := i64(img.width) * i64(img.height)
	if count > i64(max(i32)) || i64(len(img.pixels)) < count {
		return nil, .Invalid_Dimensions
	}
	total := HEADER_SIZE + int(count) * 4
	out, merr := make([]u8, total, allocator)
	if merr != nil {
		return nil, .Out_Of_Memory
	}
	copy(out[0:8], transmute([]u8)string(MAGIC))
	write_u32_le(out, 8, u32(img.width))
	write_u32_le(out, 12, u32(img.height))
	for i in 0 ..< int(count) {
		write_u32_le(out, HEADER_SIZE + i * 4, img.pixels[i])
	}
	return out, .None
}

// decode_cached parses cache-format bytes back into premultiplied
// pixels. Any malformed header, length mismatch or non-premultiplied
// pixel is Corrupt_Cache; nothing panics on untrusted bytes.
@(require_results)
decode_cached :: proc(data: []u8, allocator: mem.Allocator = context.allocator) -> (gfx_image.Canvas_Image, Error) {
	if len(data) < HEADER_SIZE {
		return {}, .Corrupt_Cache
	}
	if string(data[:8]) != MAGIC {
		return {}, .Corrupt_Cache
	}
	w := i64(read_u32_le(data, 8))
	h := i64(read_u32_le(data, 12))
	if w <= 0 || h <= 0 || w > 4096 || h > 4096 {
		return {}, .Corrupt_Cache
	}
	count := w * h
	if count > i64(max(i32)) {
		return {}, .Corrupt_Cache
	}
	if i64(len(data)) != HEADER_SIZE + count * 4 {
		return {}, .Corrupt_Cache
	}
	pixels, merr := make([]u32, int(count), allocator)
	if merr != nil {
		return {}, .Out_Of_Memory
	}
	for i in 0 ..< int(count) {
		pixel := read_u32_le(data, HEADER_SIZE + i * 4)
		alpha := (pixel >> 24) & 255
		red := (pixel >> 16) & 255
		green := (pixel >> 8) & 255
		blue := pixel & 255
		if red > alpha || green > alpha || blue > alpha {
			delete(pixels, allocator)
			return {}, .Corrupt_Cache
		}
		pixels[i] = pixel
	}
	return gfx_image.Canvas_Image{pixels = pixels, width = i32(w), height = i32(h)}, .None
}

format_u64_decimal :: proc(value: u64, allocator: mem.Allocator) -> (string, Error) {
	digits: [20]byte
	n := 0
	v := value
	for {
		digits[n] = byte('0' + v % 10)
		n += 1
		v /= 10
		if v == 0 {
			break
		}
	}
	out, merr := make([]u8, n, allocator)
	if merr != nil {
		return "", .Out_Of_Memory
	}
	for i in 0 ..< n {
		out[i] = digits[n - 1 - i]
	}
	return string(out), .None
}

// cache_path is <cache_dir>/<download_id>.fdmthumb. The caller owns
// the result. cache_dir may carry a trailing slash.
@(require_results)
cache_path :: proc(cache_dir: string, download_id: u64, allocator: mem.Allocator = context.allocator) -> (string, Error) {
	if len(cache_dir) == 0 {
		return "", .Bad_Url
	}
	id_text, ferr := format_u64_decimal(download_id, allocator)
	if ferr != .None {
		return "", ferr
	}
	defer delete(id_text, allocator)
	dir := cache_dir
	for len(dir) > 1 && dir[len(dir) - 1] == '/' {
		dir = dir[:len(dir) - 1]
	}
	joiner := "/" if dir != "/" else ""
	out, jerr := strings.concatenate([]string{dir, joiner, id_text, ".fdmthumb"}, allocator)
	if jerr != nil {
		return "", .Out_Of_Memory
	}
	return out, .None
}
